import Foundation
import Network
import CryptoKit

@MainActor protocol LoginBrowser: AnyObject {
    func open(_ url: URL, onClose: @escaping @MainActor (Bool) -> Void) -> Bool
    func close()
}

// Short-lived loopback redirect for the Codex authorization-code flow.
// Only accept the response to this request. Never log URLs or request bytes.
@MainActor final class BrowserLogin {
    static let redirect = "http://127.0.0.1:1455/auth/callback"
    private let state = UUID().uuidString
    let verifier = UUID().uuidString + UUID().uuidString
    private let listener: NWListener
    private var clients: [NWConnection] = []
    private let events = AsyncThrowingStream<String, Error>.makeStream()
    private var finished = false

    init() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:1455)
        listener = try NWListener(using:params)
    }

    func authorizeURL(client:String) -> URL {
        let hash = Data(SHA256.hash(data:Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_")
            .replacingOccurrences(of:"=",with:"")
        var url = URLComponents(string:"https://auth.openai.com/oauth/authorize")!
        url.queryItems = ["response_type":"code","client_id":client,"redirect_uri":Self.redirect,
            "scope":"openid profile email offline_access","state":state,"code_challenge":hash,"code_challenge_method":"S256",
            "id_token_add_organizations":"true","codex_cli_simplified_flow":"true","originator":"glide"]
            .map { URLQueryItem(name:$0.key,value:$0.value) }
        return url.url!
    }

    func authorize(client: String, browser: (any LoginBrowser)?,
                   fallback: @escaping @MainActor (URL) -> Void) async throws -> String {
        // End the browser before token exchange, including on timeout or cancellation.
        defer { browser?.close() }
        return try await wait { [self] in
            let url = authorizeURL(client: client)
            guard let browser else { fallback(url); return }
            let opened = browser.open(url) { [weak self] cancelled in
                guard let self, !self.finished else { return }
                if cancelled { self.events.continuation.finish(throwing: CancellationError()) }
                else { self.events.continuation.finish(throwing: GlideError("Browser sign-in interrupted. Try the code option.")) }
            }
            // Never reopen login after an explicit cancellation.
            if !opened { fallback(url) }
        }
    }

    func wait(onReady:@escaping @MainActor () -> Void) async throws -> String {
        let timeout = Task {
            try await Task.sleep(for:.seconds(300))
            events.continuation.finish(throwing:GlideError("Sign-in timed out. Try again."))
        }
        defer {
            finished = true
            timeout.cancel()
            listener.cancel()
            clients.forEach { $0.cancel() }
            clients.removeAll()
            events.continuation.finish()
        }
        listener.stateUpdateHandler = { [weak self] status in
            Task { @MainActor in
                guard let self, !self.finished else { return }
                switch status {
                case .ready: onReady()
                case .failed, .waiting:
                    self.events.continuation.finish(throwing:GlideError("Browser sign-in unavailable. Try the code option."))
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self, !self.finished, self.clients.count < 8 else { connection.cancel(); return }
                self.clients.append(connection)
                connection.start(queue:.main)
                self.read(connection,Data())
            }
        }
        listener.start(queue:.main)
        for try await code in events.stream { try Task.checkCancellation(); return code }
        throw CancellationError()
    }

    private func read(_ connection:NWConnection, _ previous:Data) {
        connection.receive(minimumIncompleteLength:1,maximumLength:8192) { [weak self] bytes,_,complete,error in
            Task { @MainActor in
                guard let self, !self.finished else { connection.cancel(); return }
                let data = previous + (bytes ?? Data())
                guard data.count <= 16384, error == nil else { self.close(connection); return }
                guard let end = data.range(of:Data("\r\n\r\n".utf8)) else {
                    if complete { self.close(connection) } else { self.read(connection,data) }
                    return
                }
                let lines = String(decoding:data[..<end.lowerBound],as:UTF8.self).components(separatedBy:"\r\n")
                let parts = lines[0].split(separator:" ")
                guard parts.count == 3, parts[0] == "GET",
                      lines.contains(where:{ $0.lowercased() == "host: 127.0.0.1:1455" }),
                      let url = URLComponents(string:String(parts[1])), url.path == "/auth/callback",
                      let fields = url.queryItems, fields.filter({ $0.name == "state" }).map(\.value) == [self.state] else {
                    self.close(connection); return
                }
                let code = fields.first(where:{ $0.name == "code" })?.value
                let response = "HTTP/1.1 200 OK\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Type: text/plain; charset=utf-8\r\nConnection: close\r\n\r\n" + String(localized: "Return to SkyPhone to finish.")
                connection.send(content:Data(response.utf8),completion:.contentProcessed { _ in connection.cancel() })
                if let code, !code.isEmpty { self.events.continuation.yield(code) }
                else { self.events.continuation.finish(throwing:GlideError("Sign-in wasn’t approved.")) }
            }
        }
    }
    private func close(_ connection:NWConnection) {
        connection.cancel()
        clients.removeAll { $0 === connection }
    }
}
