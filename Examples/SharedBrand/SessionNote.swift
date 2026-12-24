import Foundation

// Plain text only. Only the bounded preview goes into a Live Activity.
// Never pass these strings to input delivery or the diagnostic recorder.
struct SessionNote: Codable, Hashable, Sendable {
    enum Kind: String, Codable { case progress, reply, help, done }
    let kind: Kind
    let text: String

    init?(_ kind: Kind, _ raw: String?) {
        guard let raw else { return nil }
        let clean = String(raw.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0)
        }).trimmingCharacters(in:.whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        self.kind = kind
        text = kind == .progress ? Self.clip(clean,bytes:240) : clean
    }

    private static func clip(_ value:String,bytes:Int) -> String {
        guard value.utf8.count > bytes else { return value }
        var result = ""
        for character in value {
            if result.utf8.count + character.utf8.count > bytes - 3 { break }
            result.append(character)
        }
        return result + "…"
    }

    // Processing text changes several times during a command. Keep it in-app
    // so the system does not animate the compact activity for every step.
    var showsInLiveActivity: Bool { kind != .progress }

    var needsAlert: Bool {
        kind == .reply || kind == .help
    }

    var preview: SessionNote {
        let compact = text.split(whereSeparator: { $0.isWhitespace }).joined(separator:" ")
        return SessionNote(kind,Self.clip(compact,bytes:240)) ?? self
    }

    func appending(_ fragment: SessionNote) -> SessionNote {
        guard fragment.text != text else { return self }
        return SessionNote(kind,text + "\n" + fragment.text) ?? self
    }

    static func ink(_ body: [String:Any]) -> SessionNote? {
        guard body["type"] as? String == "computer.ink" else { return nil }
        let ink = body["ink"] as? [String:Any] ?? body
        guard let tool = (ink["tool"] ?? body["tool"]) as? String,
              tool.caseInsensitiveCompare("text1") == .orderedSame
                  || tool.caseInsensitiveCompare("text") == .orderedSame else { return nil }
        guard let reply = SessionNote(.reply,(ink["text"] ?? body["text"]) as? String) else { return nil }
        for (prefix,kind) in [("[done]",Kind.done),("[help]",.help)] where reply.text.lowercased().hasPrefix(prefix) {
            return SessionNote(kind,String(reply.text.dropFirst(prefix.count)))
        }
        return reply
    }

    static func label(_ event: [String:Any]) -> SessionNote? {
        guard event["type"] as? String == "computer.label.updated" else { return nil }
        return SessionNote(.progress,event["title"] as? String)
    }
}

struct SavedReply: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let date: Date
    let note: SessionNote

    static func insert(_ entry: SavedReply, into items: inout [SavedReply]) -> [UUID] {
        items.removeAll { $0.id == entry.id }
        items.insert(entry,at:0)
        let expired = items.dropFirst(30).map(\.id)
        items.removeLast(expired.count)
        return expired
    }
}

// Keep transient connection status separate from answers and saved history.
enum ControlIssue: String, Codable, Sendable {
    case screen, touch, orientation, safety, silent, muted, interrupted, disconnected, service, confirmation

    var title: String {
        switch self {
        case .screen: String(localized: "Waiting for the screen")
        case .touch: String(localized: "Waiting for touch control")
        case .orientation: String(localized: "Rotate your iPhone")
        case .safety: String(localized: "Checking this action")
        case .silent: String(localized: "No sound detected")
        case .muted: String(localized: "Paused · Mic muted")
        case .interrupted: String(localized: "Paused · Audio interrupted")
        case .disconnected: String(localized: "Phone disconnected")
        case .service: String(localized: "Connection lost")
        case .confirmation: String(localized: "Confirmation needed")
        }
    }

    var hint: String {
        switch self {
        case .screen: String(localized: "Unlock your iPhone and keep the screen on.")
        case .touch: String(localized: "If control doesn’t return, reconnect in SkyPhone.")
        case .orientation: String(localized: "Hold your iPhone upright to continue.")
        case .safety: String(localized: "Wait for the check to finish.")
        case .silent: String(localized: "Check your microphone and audio input.")
        case .muted: String(localized: "Open SkyPhone to unmute and resume.")
        case .interrupted: String(localized: "Resume in SkyPhone when your audio is available.")
        case .disconnected: String(localized: "Open SkyPhone to reconnect this iPhone.")
        case .service: String(localized: "Check your network and start another session.")
        case .confirmation: String(localized: "Review the action on your iPhone before continuing.")
        }
    }
}

struct ControlWait {
    private var candidate: ControlIssue?
    private var since = 0.0
    mutating func update(_ reason: ControlIssue?, now: Double) -> ControlIssue? {
        if reason != candidate {
            candidate = reason
            since = now
        }
        // Let the bounded capture recovery finish before requesting assistance.
        let threshold = reason == .screen || reason == .touch ? 5.2 : 1.5
        return now - since >= threshold ? reason : nil
    }
}
