import DeviceHubMedia
import SwiftUI
import DeviceHubClient
import DeviceHubCore
import NetworkExtension
import Network
import UIKit
import UserNotifications

// The last failed setup step belongs to the phone. Keep connectedOnce for
// account checks, analytics and the saved pairing. A test tap is optional.
enum PhoneSetupRecovery: String {
    static let key = "glide.phoneSetupRecovery"
    case none, vpn, verification, pairAgain

    init?(issue: DiscoveryIssue) {
        switch issue {
        case .vpnDisconnected: self = .vpn
        case .verificationFailed: self = .verification
        case .verificationRejected: self = .pairAgain
        case .localNetworkDenied, .noResponse, .browserStopped: return nil
        }
    }

    var guidance: String {
        switch self {
        case .none: ""
        case .vpn: String(localized: "SkyPhone needs a local connection for phone control. Resume setup to review the VPN request.")
        case .verification: String(localized: "SkyPhone found this iPhone but couldn’t verify the connection. Keep it unlocked with Wi-Fi on and reconnect using your saved pairing.")
        case .pairAgain: String(localized: "This iPhone rejected the saved pairing. Pair again in Developer Mode.")
        }
    }
}

struct PhoneSetup: View {
    @Bindable var model: ProbeModel
    @State private var vpnChoice = VPNChoice(.setup)
    var continueToNotifications: (() -> Void)? = nil
    @State private var offerNotifications = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("glide.connectedOnce") private var returning = false
    @AppStorage(PhoneSetupRecovery.key) private var recovery = PhoneSetupRecovery.none
    @State private var journey = SetupJourney(emit: SkyPhoneAnalytics.setup)
    @Environment(\.scenePhase) private var phase
    @State private var stage: Stage = .welcome
    @State private var work: Task<Void,Never>?
    @State private var missingImage: DeviceSummary?
    @State private var preparingImage = false
    @State private var showingFeedback = false
    @State private var connectionSource: SetupJourney.ConnectionSource?
    @State private var phoneCheck: PhoneCheck?
    @State private var preparationStep: PreparationStep?
    @State private var issue = ""
    @State private var openSettings = false
    @State private var retryPair = false
    private enum DiscoveryStatus {
        case checking, visibleLocally, unavailable, notVisible, denied, stopped

        var message: String {
            switch self {
            case .checking: String(localized: "Checking the local network…")
            case .visibleLocally: String(localized: "SkyPhone is visible on the local network. Check Developer Mode in Settings.")
            case .unavailable: String(localized: "SkyPhone couldn’t start discovery. Check Wi-Fi and Local Network access before retrying.")
            case .notVisible: String(localized: "SkyPhone couldn’t find its pairing service. Check Wi-Fi and Local Network access before retrying.")
            case .denied: String(localized: "Local Network access is blocked. Open SkyPhone settings, turn on Local Network, then return and try again.")
            case .stopped: String(localized: "Discovery stopped. If Developer Mode is still missing, try again.")
            }
        }
    }
    @State private var discoveryStatus: DiscoveryStatus = .checking
    @State private var retriedDiscovery = false
    @State private var helpExpanded = false
    @State private var returningFromNetworkSettings = false
    @State private var needsPairingRetry = false
    @State private var wifi = SetupJourney.WiFiRecovery()
    @State private var handoff = SetupJourney.Handoff()
    @State private var nearbyHosts: NWBrowser?
    @State private var showModeHelp = false
    // Only the user can confirm the switch. A Bonjour result is not that confirmation.
    @State private var completedModeStep = false
    @State private var modeDisabled = false
    @State private var tools = false

    enum Stage {
        case welcome, starting, reveal, preparingPairing, pair, pairing, expired, choose, finding, ready, failed
        var progress: Int {
            switch self {
            case .welcome, .starting: 1
            case .reveal, .preparingPairing: 2
            default: 3
            }
        }
    }

    private var waitingForPeer: Bool {
        guard stage == .pairing, model.pairing, model.advertising,
              let attempt = model.pairingAttempt else { return false }
        return attempt.phase == .awaitingApproval && attempt.failure == nil && !attempt.expired()
    }

    private func recordHandoff(_ phase: ScenePhase) {
        if phase == .background {
            if let event = handoff.leave(waitingForPeer: waitingForPeer, starting: stage == .pairing && (!model.pairing || !model.advertising)) {
                journey.record(.handoff(event))
            }
            journey.record(.background)
        } else if phase == .active {
            journey.record(.resumed)
            let attempt = model.pairingAttempt
            let reachedPeer = attempt?.phase == .peerConnected || attempt?.phase == .saving ||
                attempt?.phase == .saved || attempt?.phase == .ready
            let expired = attempt?.failure == .backgroundDenied || attempt?.failure == .backgroundExpired || attempt?.failure == .timedOut ||
                attempt?.expired() == true
            if let event = handoff.resume(waitingForPeer: waitingForPeer, reachedPeer: reachedPeer, expired: expired) {
                journey.record(.handoff(event))
            }
        }
    }

    private var needsModeCheck: Bool {
        modeDisabled || (!returning && !completedModeStep && model.devices.isEmpty && !model.hasSession)
    }

    private var busy: Bool { [.starting,.reveal,.preparingPairing,.pairing,.finding].contains(stage) }
    private var pairingStep: Bool { stage == .pair || stage == .pairing }
    private var showingMode: Bool { stage == .reveal || (stage == .welcome && modeDisabled) }
    private var compactHeader: Bool { pairingStep || showingMode }
    private var deviceName: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }
    private var appName: String { Bundle.main.object(forInfoDictionaryKey:"CFBundleDisplayName") as? String ?? "SkyPhone" }
    private var title: LocalizedStringKey {
        switch stage {
        case .welcome:
            if modeDisabled { "Turn on Developer Mode" }
            else if recovery == .pairAgain { "Pair this iPhone again" }
            else { returning ? "Reconnect your iPhone" : "Give SkyPhone control" }
        case .reveal: discoveryStatus == .denied ? "Allow Local Network" : "Turn on Developer Mode"
        case .preparingPairing: "Preparing to pair"
        case .starting: "Setting up SkyPhone"
        case .pair: "Pair this \(deviceName)"
        case .pairing:
            model.pairingAttempt?.phase == .saving ? "Saving pairing" :
                (model.advertising ? "Approve in Settings" : "Starting pairing")
        case .expired: model.pairingAttempt?.failure == .deviceLocked ? "Your device locked" : "Pairing timed out"
        case .choose: "Which iPhone is this?"
        case .finding: preparingImage ? "Preparing your iPhone" : "Checking your iPhone"
        case .ready: "You’re all set"
        case .failed: missingImage == nil ? "Let’s try again" : (preparationStep == nil ? "Prepare phone control" : "Preparation stopped")
        }
    }
    private var modeDetail: LocalizedStringKey { "\(appName) needs this to control your \(deviceName)." }
    private var detail: LocalizedStringKey? {
        switch stage {
        case .welcome:
            if modeDisabled { return modeDetail }
            if recovery == .pairAgain { return LocalizedStringKey(recovery.guidance) }
            return returning
                ? "SkyPhone will use your saved pairing. Keep your iPhone unlocked and Wi-Fi on."
                : "SkyPhone needs a local connection to see your screen and tap for you. You choose when to share with OpenAI."
        case .reveal:
            return discoveryStatus == .denied ? "SkyPhone needs access to find this iPhone." : modeDetail
        case .preparingPairing: return nil
        case .starting: return "Allow the requests from iOS. You may need to enter your iPhone passcode."
        case .pair: return nil
        case .pairing:
            if model.pairingAttempt?.phase == .saving { return "Finishing the connection. Keep this iPhone unlocked." }
            return !model.advertising ? "Wait until SkyPhone is visible in Settings." : nil
        case .expired: return "Keep this \(deviceName) unlocked. Tap Retry pairing, then return to Settings → Privacy & Security → Developer Mode."
        case .choose: return "Choose only the iPhone you’re holding."
        case .finding:
            if let phoneCheck { return "\(phoneCheck.title)… Keep SkyPhone open and your iPhone unlocked." }
            if preparingImage {
                let activity = preparationStep?.activity ?? String(localized: "Connecting to your iPhone")
                return "\(activity)… Keep this screen open and your iPhone unlocked."
            }
            return "Keep Wi-Fi on. SkyPhone is checking the screen and touch controls."
        case .ready: return "Your iPhone is connected. Screen sharing with OpenAI starts only when you start a live session."
        case .failed: return LocalizedStringKey(issue)
        }
    }
    private var symbol: String {
        switch stage {
        case .reveal where discoveryStatus == .denied: "network"
        case .welcome, .starting, .reveal: "lock.shield.fill"
        case .pair, .pairing: "gearshape.fill"
        case .ready: "checkmark"
        case .expired: "clock.arrow.circlepath"
        case .failed: "arrow.clockwise"
        default: "iphone"
        }
    }

    private var setupReport: String {
        let device = UIDevice.current
        let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "unknown"
        let vpn = model.localConnection.status == .connected ? "connected" : "not connected"
        let network = (stage == .reveal && discoveryStatus == .denied) || model.lastFailure == .localNetworkDenied ? "denied" : "unknown"
        return [
            "SkyPhone \(build), \(device.model), \(device.systemName) \(device.systemVersion)",
            "VPN now: \(vpn), local network permission: \(network)",
            journey.supportID.map { "Support reference: " + $0 },
            connectionSource.map { "Connection source: " + $0.rawValue },
            phoneCheck.map { "Last check: " + $0.rawValue }, model.pairingSummary, journey.summary
        ].compactMap { $0 }.joined(separator:"\n")
    }

    @ViewBuilder private var reportButton: some View {
        if SendFeedback.endpoint != nil {
            Button("Report setup issue") { showingFeedback = true }
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing:20) {
                if stage != .ready && stage != .failed && !returning {
                    HStack(spacing:6) {
                        ForEach(1...3,id:\.self) { i in
                            Capsule().fill(i <= stage.progress ? Color.blue : Color.blue.opacity(0.14)).frame(height:5)
                        }
                    }.frame(width:116).accessibilityLabel("Step \(stage.progress) of 3")
                }
                if stage != .pairing || !model.advertising {
                    Image(systemName:symbol).font(.system(size:compactHeader ? 25 : 36,weight:.medium))
                        .foregroundStyle(.white).frame(width:compactHeader ? 58 : 86,height:compactHeader ? 58 : 86)
                        .background(LinearGradient(colors:[.cyan,.blue,.indigo],startPoint:.topLeading,endPoint:.bottomTrailing),in:Circle())
                        .shadow(color:.blue.opacity(0.2),radius:14,y:7).accessibilityHidden(true)
                }
                VStack(spacing:10) {
                    Text(title).font(.title.bold()).tracking(-0.6).accessibilityAddTraits(.isHeader)
                    if let detail {
                        Text(detail).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                }.multilineTextAlignment(.center)
                if busy && stage != .reveal && !(stage == .pairing && model.advertising) { ProgressView().accessibilityLabel(Text(title)) }
                if stage == .failed, let reference = journey.supportID {
                    Text("Support reference \(reference)").font(.footnote).foregroundStyle(.secondary)
                }
                if model.chatGPTUnreachable && !busy && stage != .welcome {
                    VStack(spacing: 6) {
                        Text(model.vpnRecoveryHint).font(.subheadline).fixedSize(horizontal:false,vertical:true)
                        VPNRecoveryActions(model:model, disconnect:disconnect)
                    }.padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius:16))
                }
                instructions
                if showingMode { buttons }
            }.padding(.horizontal,24).padding(.vertical,20).frame(maxWidth:.infinity)
        }
        // Start pairing instructions at the top even if the instructions were scrolled.
        .id(stage == .pairing)
        .background(LinearGradient(
            colors:[colorScheme == .dark ? Color.blue.opacity(0.15) : Color(red:0.9,green:0.95,blue:1),
                    Color(uiColor:.systemBackground)],
            startPoint:.top,endPoint:.bottom
        ).ignoresSafeArea())
        .safeAreaInset(edge:.bottom) {
            if !busy && !showingMode && stage != .choose && stage != .pair {
                VStack(spacing:12) { buttons }.frame(maxWidth:.infinity)
                    .padding(.horizontal,24).padding(.vertical,12)
            }
        }
        .navigationTitle("Phone setup").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.cancellationAction) {
                Button((busy && stage != .reveal) || stage == .choose ? "Cancel" : "Close") {
                    if stage == .pairing, model.pairing, !model.pairedNow {
                        model.pairingFailed(.cancelled, cancellationSource: .setupClosed)
                    }
                    journey.record(.exited)
                    if stage == .starting && recovery == .none && model.localConnection.status != .connected { recovery = .vpn }
                    if stage == .reveal { endDiscovery() }
                    else if busy || stage == .choose { disconnect() }
                    dismiss()
                }
            }
            if !busy && (model.hasSession || !model.devices.isEmpty || model.localConnection.status == .connected) {
                ToolbarItem(placement:.primaryAction) {
                    Menu {
                        if model.hasSession || model.agentRun != nil {
                            Button("Other controls",systemImage:"slider.horizontal.3") { tools = true }
                        }
                        if model.hasSession || model.localConnection.status == .connected {
                            Button("Disconnect",systemImage:"power",role:.destructive) { disconnect() }
                        }
                        if !model.devices.isEmpty {
                            Button("Pair again",systemImage:"arrow.clockwise") { journey.record(.recovery(.pairAgain)); begin(forcePair:true) }
                        }
                    } label: { Image(systemName:"ellipsis.circle") }.accessibilityLabel("More options")
                }
            }
        }
        .inlineVPNChoice(vpnChoice, offerDownload: !returning && !simulatedVPN)
        .interactiveDismissDisabled(busy)
        .onReceive(NotificationCenter.default.publisher(for: LocalPairing.connected)) { _ in
            guard waitingForPeer else { return }
            LocalPairing.allow(false)
            model.pairingAdvanced(.peerConnected)
            journey.record(.step(.peer))
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            LocalPairing.allow(false)
            if waitingForPeer { model.interruptWaitingForUnlock() }
        }
        .onChange(of: phase) { _, phase in
            recordHandoff(phase)
            if phase == .active && returningFromNetworkSettings && stage == .reveal && discoveryStatus == .denied {
                returningFromNetworkSettings = false
                retryDiscovery(.discoveryRetry)
            }
        }
        // Browse during the instructions, without adding a delay to pairing.
        .onChange(of: phase == .active && (pairingStep || stage == .expired), initial: true) { _, needed in
            nearbyHosts?.cancel()
            nearbyHosts = needed ? PairingHostLabel.browse() : nil
        }
        .onDisappear {
            nearbyHosts?.cancel()
            nearbyHosts = nil
            if !showModeHelp && !tools && !showingFeedback { journey.record(.exited) }
            if stage == .reveal { endDiscovery() }
        }
        .task {
            guard continueToNotifications != nil, !returning, SessionNotifications.preferred else { return }
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            offerNotifications = settings.authorizationStatus == .notDetermined
        }
        .onAppear {
            journey.start(returning:returning)
            guard stage == .welcome else { return }
            guard !modeDisabled else { return }
            // A cached frame must not bypass an outstanding reconnect.
            if recovery == .pairAgain { return }
            if recovery == .none && model.phoneReady { journey.record(.step(.ready)); stage = .ready }
            else if model.localConnection.status == .connected && model.initialized && !model.hasSession {
                if model.devices.isEmpty { showUnpairedSetup() }
                else if model.devices.count > 1 || (UserDefaults.standard.string(forKey:"glide.lastPhone").map { saved in
                    !model.devices.contains { $0.id.rawValue == saved }
                } ?? false) { journey.record(.step(.choose)); stage = .choose }
            }
            else if model.agentRun != nil { tools = true }
        }
        .onChange(of:model.phoneReady) { _, ready in
            if stage == .ready && !ready && !tools { stage = .welcome }
        }
        .task { await observeWiFi() }
        .onChange(of: wifi.path) { _, _ in resumeDiscoveryIfNeeded() }
        .onChange(of: discoveryFailed) { _, _ in resumeDiscoveryIfNeeded() }
        .onChange(of: canResumeDiscovery) { _, _ in resumeDiscoveryIfNeeded() }
        .sheet(isPresented:$showingFeedback) {
            if let endpoint = SendFeedback.endpoint {
                NavigationStack {
                    SendFeedback(endpoint:endpoint, pairingSummary:setupReport, diagnostics:true)
                        .toolbar {
                            ToolbarItem(placement:.cancellationAction) {
                                Button("Close") { showingFeedback = false }
                            }
                        }
                }
            }
        }
        .sheet(isPresented:$showModeHelp) {
            NavigationStack {
                ScrollView {
                    VStack(alignment:.leading,spacing:16) {
                        Text("Check this \(deviceName) first").font(.title.bold()).accessibilityAddTraits(.isHeader)
                        item("wifi","Check Wi-Fi","In Settings → Wi-Fi, turn on Wi-Fi and join a network.")
                        item("network","Allow Local Network access","In Settings → Privacy & Security → Local Network, turn on \(appName).")
                        primary("Try again on this \(deviceName)") {
                            showModeHelp = false
                            retryDiscovery(.retryAfterHelp)
                        }
                        Divider()
                        Text("Optional Mac setup").font(.title.bold()).accessibilityAddTraits(.isHeader)
                        item("1.circle.fill","Connect your \(deviceName)","Connect by cable to a trusted Mac with Xcode installed. Tap Trust if prompted.")
                        item("2.circle.fill","Start pairing in Xcode","Choose Xcode → Open Developer Tool → Device Hub. Select your \(deviceName) and click Pair if shown.")
                        item("3.circle.fill","Check Settings again","On your \(deviceName), reopen Settings → Privacy & Security and look for Developer Mode.")
                        Link("Apple’s Developer Mode guide",destination:URL(string:"https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device")!)
                            .font(.subheadline.weight(.semibold)).frame(minHeight:44)
                    }.padding(24)
                }
                .navigationTitle("Developer Mode missing?").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { showModeHelp = false } }
            }.presentationDetents([.large])
        }
        .sheet(isPresented:$tools,onDismiss:{ stage = model.phoneReady ? .ready : .welcome }) {
            NavigationStack {
                ScrollView { GlidePanel(model:model).padding() }
                    .navigationTitle("Other controls").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { tools = false } }
            }
        }
    }

    @ViewBuilder private var instructions: some View {
        switch stage {
        case .welcome where modeDisabled:
            developerModeInstructions
        case .welcome, .starting:
            VStack(spacing:18) {
                item("shield","VPN configuration","Tap Allow if asked to set up local phone control.")
                item("network","Local network","Tap Allow so SkyPhone can find this iPhone.")
            }.card()
        case .reveal where discoveryStatus == .denied:
            VStack(alignment:.leading,spacing:16) {
                item("1.circle.fill","Turn on Local Network","Use the button below to open SkyPhone’s settings.")
                Divider()
                item("2.circle.fill","Come back to SkyPhone","We’ll check again when you return.")
            }.card()
        case .reveal:
            developerModeInstructions
        case .expired:
            EmptyView()
        case .pair:
            Text("You’ll approve SkyPhone in Developer Mode on this \(deviceName).")
                .multilineTextAlignment(.center)
            primary("Start pairing") { retryWaitingPairing() }
        case .pairing:
            if model.advertising && (waitingForPeer || model.pairingAttempt?.phase == .peerConnected) {
                VStack(alignment:.leading,spacing:14) {
                    item("1.circle.fill","Open Settings","Privacy & Security → Developer Mode")
                    Divider()
                    item("2.circle.fill","Tap “Pair with \(model.pairingHostName)”","Approve the request. If iOS asks for a passcode, use the one you unlock this \(deviceName) with.")
                    Divider()
                    item("3.circle.fill","Return to \(appName)","We’ll check the connection automatically.")
                }.card()
                if model.pairingAttempt?.phase == .peerConnected {
                    Text("Finishing pairing…").font(.subheadline)
                } else if waitingForPeer {
                    if handoff.offerHelp {
                        Text("Still waiting for approval. If the pairing option is missing, restart pairing here.")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Button("Restart pairing", action: restartWaitingPairing)
                            .buttonStyle(.bordered).controlSize(.large)
                    }
                    Menu {
                        Button("Developer Mode missing?") { retryDiscovery(.pairingModeMissing) }
                        if !handoff.offerHelp {
                            Button("Restart pairing", action: restartWaitingPairing)
                        }
                    } label: {
                        Label("Pairing help",systemImage:"questionmark.circle")
                            .font(.subheadline.weight(.medium)).frame(minHeight:44)
                    }.tint(.secondary)
                }
            }
        case .choose:
            ForEach(model.devices) { device in
                Button(device.name) { work = Task { await find(device) } }.buttonStyle(.bordered)
            }
        case .ready:
            VStack(spacing:16) {
                if model.localConnection.usingExistingRoute {
                    item("shield.lefthalf.filled","Using your current VPN","SkyPhone kept your existing connection.")
                }
                item("checkmark.circle.fill","Screen connected","SkyPhone can see this iPhone locally.")
                item("hand.tap.fill","Touch controls ready","Return to SkyPhone during a live session to stop it.")
            }.card()
        default: EmptyView()
        }
    }

    private var developerModeInstructions: some View {
        VStack(alignment:.leading,spacing:12) {
            if retriedDiscovery {
                item("1.circle.fill","Check Settings again","Back out to the main Settings screen. Reopen Settings → Privacy & Security → Developer Mode. Turn it on and follow the prompts.")
            } else {
                item("1.circle.fill","Check Developer Mode","If it’s already on, tap Continue now. Otherwise, open Settings → Privacy & Security → Developer Mode and turn it on.")
            }
            if !modeDisabled {
                Button {
                    withAnimation { helpExpanded.toggle() }
                    if helpExpanded { retryDiscovery(.discoveryHelpExpanded) }
                } label: {
                    HStack {
                        Text("Developer Mode not showing?")
                        Spacer(minLength:4)
                        Image(systemName:"chevron.right")
                            .rotationEffect(.degrees(helpExpanded ? 90 : 0))
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight:44)
                    .contentShape(Rectangle())
                }
                .font(.subheadline.weight(.semibold))
                .padding(.leading,38)
                .accessibilityValue(helpExpanded ? "Expanded" : "Collapsed")
                .accessibilityHint(helpExpanded ? "Hides help." : "Shows help and tries to reveal Developer Mode in Settings.")
                if helpExpanded {
                    VStack(spacing:8) {
                        HStack {
                            if discoveryStatus == .checking { ProgressView().controlSize(.small) }
                            Text(discoveryFailed && wifi.path == .unavailable
                                 ? String(localized: "Join a network in Settings → Wi-Fi, then return to SkyPhone.")
                                 : discoveryStatus.message)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal:false,vertical:true)
                        }
                        Button("Still missing?") {
                            journey.record(.recovery(.macHelp))
                            showModeHelp = true
                        }
                        .frame(minHeight:44)
                        .accessibilityHint("Shows Wi-Fi, Local Network and optional Mac steps.")
                        Button(action:{ retryDiscovery(.discoveryRetry) }) {
                            Label("Try showing Developer Mode again",systemImage:"arrow.clockwise")
                                .multilineTextAlignment(.center)
                                .frame(maxWidth:.infinity,minHeight:36)
                        }
                        .buttonStyle(.bordered)
                        .disabled(discoveryStatus == .checking)
                        reportButton
                    }
                    .font(.subheadline.weight(.semibold))
                }
            }
            Divider()
            item("2.circle.fill","Return to \(appName)", needsPairingRetry
                 ? "Once Developer Mode is on, return here and tap Retry pairing."
                 : "Once it’s on, come back and tap Continue to start pairing.")
            if modeDisabled { reportButton }
        }.card()
    }

    private var appSettingsButton: some View {
        Button("Open SkyPhone settings") {
            journey.record(.recovery(.openSettings))
            UIApplication.shared.open(URL(string:UIApplication.openSettingsURLString)!)
        }
    }

    private func retryDiscovery(_ source: SetupJourney.Recovery) {
        if stage == .pairing {
            guard waitingForPeer, !model.pairedNow else { return }
            // A fresh pairing host owns a different challenge. Do not count
            // deliberate Developer Mode recovery as abandoning setup.
            model.pairingFailed(.developerModeRetry)
            needsPairingRetry = true
        }
        journey.record(.recovery(source))
        retriedDiscovery = true
        helpExpanded = true
        reveal()
    }

    private func item(_ icon:String,_ name:LocalizedStringKey,_ body:LocalizedStringKey) -> some View {
        HStack(alignment:.top,spacing:12) {
            Image(systemName:icon).font(.title3).foregroundStyle(.blue).frame(width:26)
            VStack(alignment:.leading,spacing:4) {
                Text(name).font(.headline)
                Text(body).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    @ViewBuilder private var buttons: some View {
        switch stage {
        case .welcome where modeDisabled:
            primary("Continue") { journey.record(.step(.continued)); continueAfterModeCheck() }
        case .reveal where discoveryStatus == .denied:
            primary("Open SkyPhone Settings") {
                returningFromNetworkSettings = true
                journey.record(.recovery(.openSettings))
                UIApplication.shared.open(URL(string:UIApplication.openSettingsURLString)!) { opened in
                    if !opened { returningFromNetworkSettings = false }
                }
            }
            Menu {
                Button("Try again") { retryDiscovery(.discoveryRetry) }
                Button("Developer Mode help") { journey.record(.recovery(.macHelp)); showModeHelp = true }
                reportButton
            } label: {
                Label("Need help?",systemImage:"questionmark.circle").font(.subheadline.weight(.medium)).foregroundStyle(.secondary).frame(minHeight:44)
            }.tint(.secondary)
        case .reveal:
            primary(needsPairingRetry ? "Retry pairing" : "Continue") {
                journey.record(.step(.continued))
                if needsPairingRetry { journey.record(.recovery(.pairingRetryRequested)) }
                endDiscovery(continueSetup:true)
            }
        case .welcome:
            if recovery == .pairAgain {
                primary("Pair again") { journey.record(.recovery(.pairAgain)); begin(forcePair:true) }
            } else {
                primary(returning ? "Reconnect" : "Continue") { begin() }
            }
        case .expired:
            primary("Retry pairing") {
                guard stage == .expired, !model.pairedNow else { return }
                journey.record(.recovery(.pairingRetryRequested))
                retryWaitingPairing()
            }
        case .ready:
            if offerNotifications, let continueToNotifications {
                primary("Continue", action:continueToNotifications)
            } else {
                primary("Done") { dismiss() }
            }
        case .failed:
            if let phone = missingImage {
                primary(preparationStep == nil ? "Prepare iPhone" : "Retry preparation") {
                    journey.record(.recovery(.preparePhone))
                    work = Task { await find(phone, prepareImage:true) }
                }
                Button("Check again without downloading") { journey.record(.recovery(.checkWithoutDownload)); begin() }
            } else {
                if openSettings { appSettingsButton }
                if phoneCheck == .discovery && connectionSource == .saved && !retryPair {
                    Button("Pair again") {
                        journey.record(.recovery(.pairAgain))
                        begin(forcePair:true)
                    }.frame(minHeight:44)
                }
                primary(retryPair ? (connectionSource == .saved ? "Pair again" : "Retry pairing") : "Try again") {
                    journey.record(.recovery(retryPair ? .pairAgain : .retry))
                    begin(forcePair:retryPair)
                }
            }
            reportButton
        default: EmptyView()
        }
    }

    private func primary(_ text:LocalizedStringKey, action:@escaping ()->Void) -> some View {
        Button(action:action) {
            Text(text).font(.headline).frame(maxWidth:.infinity,minHeight:56)
                .foregroundStyle(.white).background(Color(red:0.14,green:0.35,blue:0.88),in:RoundedRectangle(cornerRadius:20))
        }.disabled(model.closing)
    }

    private func showUnpairedSetup() {
        if needsModeCheck {
            helpExpanded = false
            retriedDiscovery = false
            reveal()
        } else {
            journey.record(.step(.pair))
            stage = .pair
        }
    }

    // Publication alone doesn't
    // confirm local visibility, and neither signal tells us the iOS switch state.
    private func reveal() {
        let previous = work
        previous?.cancel()
        discoveryStatus = .checking
        journey.record(.step(.mode))
        stage = .reveal
        work = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await model.cancelPairing()
            guard !Task.isCancelled else { return }
            await model.prepare()
            guard !Task.isCancelled else { return }
            // Saved devices can load asynchronously during first preparation.
            if !retriedDiscovery && !needsModeCheck {
                stage = .welcome
                return
            }
            guard model.canStart, let name = try? await model.pairingServiceName(),
                  !Task.isCancelled, model.canStart else {
                if !Task.isCancelled {
                    journey.record(.blocked(.discoveryUnavailable))
                    discoveryStatus = .unavailable
                    helpExpanded = true
                }
                return
            }
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-simulateDiscoveryDenied") {
                showDiscoveryDenial()
                return
            }
            #endif
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = true
            let browser = NWBrowser(for: .bonjour(type:"_remotepairing-pairable-host._tcp", domain:"local."), using:parameters)
            browser.start(queue:.main)
            defer { browser.cancel() }
            model.startPairing(discoveryOnly:true)
            var visibleLocally = false
            let start = ContinuousClock.now
            while model.pairing && !Task.isCancelled {
                // An empty browse alone says nothing about permission.
                switch browser.state {
                case .waiting(.dns(-65570)), .failed(.dns(-65570)):
                    showDiscoveryDenial()
                    await model.cancelPairing()
                    return
                default: break
                }
                if !visibleLocally && model.advertising && browser.browseResults.contains(where: {
                    guard case let .service(found, _, _, _) = $0.endpoint else { return false }
                    return found == name
                }) {
                    discoveryStatus = .visibleLocally
                    visibleLocally = true
                    journey.record(.step(.visible))
                }
                if start.duration(to:.now) > .seconds(visibleLocally ? 120 : 20) { break }
                do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            let denied = model.lastFailure == .localNetworkDenied
            await model.cancelPairing()
            guard !Task.isCancelled else { return }
            if denied {
                showDiscoveryDenial()
            } else if visibleLocally {
                discoveryStatus = .stopped
            } else {
                journey.record(.blocked(.discoveryNotVisible))
                discoveryStatus = .notVisible
                helpExpanded = true
            }
        }
    }

    private func showDiscoveryDenial() {
        journey.record(.blocked(.localNetworkDenied))
        discoveryStatus = .denied
        helpExpanded = true
    }

    private func continueAfterModeCheck() {
        retriedDiscovery = false
        if needsPairingRetry {
            needsPairingRetry = false
            begin(forcePair:true, refreshed:true)
        } else if modeDisabled {
            modeDisabled = false
            begin()
        } else {
            completedModeStep = true
            if (simulatedVPN || model.localConnection.status == .connected) && model.initialized && model.devices.isEmpty {
                pair()
            } else {
                // Recheck the tunnel if Settings interrupted the connection.
                begin()
            }
        }
    }

    private func endDiscovery(continueSetup:Bool = false) {
        let previous = work
        previous?.cancel()
        stage = .preparingPairing
        work = Task {
            await previous?.value
            await model.cancelPairing()
            guard !Task.isCancelled else { return }
            if continueSetup { continueAfterModeCheck() } else { stage = .welcome }
        }
    }

    private func disconnect() {
        work?.cancel()
        model.clearVPNWarning()
        model.localConnection.disconnect()
        stage = .welcome
        work = Task { await model.stop() }
    }

    private var simulatedVPN: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-simulateSetupVPN") { return true }
        #endif
        return false
    }

    private var discoveryFailed: Bool {
        stage == .reveal && (discoveryStatus == .unavailable || discoveryStatus == .notVisible)
    }

    private var canResumeDiscovery: Bool {
        phase == .active && !showModeHelp && !showingFeedback && !tools
    }

    private func resumeDiscoveryIfNeeded() {
        if wifi.shouldRetry(failedDiscovery:discoveryFailed, canResume:canResumeDiscovery) {
            retryDiscovery(.wifiRestored)
        }
    }

    // Observe while the sheet is visible. Never wait for this callback to start
    // the route check. A Wi-Fi-specific path can be down on a usable local VPN.
    private func observeWiFi() async {
        let monitor = NWPathMonitor(requiredInterfaceType:.wifi)
        let (stream, sink) = AsyncStream<SetupJourney.WiFiRecovery.Path>.makeStream(
            bufferingPolicy:.bufferingNewest(1))
        monitor.pathUpdateHandler = { path in
            switch path.status {
            case .satisfied: sink.yield(.available)
            case .unsatisfied: sink.yield(.unavailable)
            default: sink.yield(.unknown)
            }
        }
        monitor.start(queue:DispatchQueue(label:"skyphone.setup.wifi"))
        defer { monitor.cancel(); sink.finish() }
        for await path in stream {
            guard !Task.isCancelled else { return }
            wifi.path = path
        }
    }

    private func begin(forcePair:Bool = false, refreshed:Bool = false) {
        phoneCheck = nil
        connectionSource = nil
        preparationStep = nil
        missingImage = nil
        stage = .starting
        openSettings = false
        retryPair = false
        // A timeout is shown immediately. Serialize a subsequent retry with
        // the previous transport shutdown, even when disconnect takes time.
        let previous = work
        work = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            if model.hasSession || model.agentRun != nil || model.initialized { await model.stop() }
            guard !Task.isCancelled else { return }
            if !simulatedVPN && !returning && model.localConnection.status != .connected {
                journey.record(.wifi(wifi.path))
            }
            journey.record(.step(.vpn))
            do {
                #if DEBUG && targetEnvironment(simulator)
                if simulatedVPN && ProcessInfo.processInfo.arguments.contains("-simulateVPNConflict") {
                    guard await vpnChoice.confirm() else { throw CancellationError() }
                }
                #endif
                if !simulatedVPN { try await model.connectLocalVPN(confirmSwitch: vpnChoice.confirm) }
            } catch is CancellationError {
                if !Task.isCancelled {
                    if recovery == .none { recovery = .vpn }
                    stage = .welcome
                }
                return
            } catch {
                if !Task.isCancelled {
                    if recovery == .none { recovery = .vpn }
                    journey.record(.blocked(.vpnFailed))
                    fail(wifi.path == .unavailable
                         ? "SkyPhone couldn’t connect. Join a network in Settings → Wi-Fi, then tap Try again. Tap Allow if asked to add the VPN."
                         : "SkyPhone couldn’t connect. Try again and tap Allow if asked to add a VPN configuration. If your VPN is required, check with your provider or IT team.")
                }
                return
            }
            guard !Task.isCancelled else { return }
            if !simulatedVPN { SkyPhoneAnalytics.vpnRoute(shared:model.localConnection.usingExistingRoute) }
            journey.record(.step(.connected))
            await model.prepare()
            guard !Task.isCancelled else { return }
            guard model.initialized else { journey.record(.blocked(.networkUnavailable)); fail("Turn on Wi-Fi and allow Local Network in SkyPhone’s settings.",settings:true); return }
            model.startDiscovery()
            if forcePair {
                // Only an explicit request for a new attempt may skip the walkthrough.
                if refreshed { pair() }
                else { journey.record(.step(.pair)); stage = .pair }
            }
            else if model.devices.isEmpty { showUnpairedSetup() }
            else if model.devices.count == 1 { await find(model.devices[0]) }
            else { journey.record(.step(.choose)); stage = .choose }
        }
    }

    private func restartWaitingPairing() {
        // Claim this attempt before yielding. A stale tap must never cancel a
        // peer approval or Keychain write that arrived after the button appeared.
        guard phase == .active, waitingForPeer, !model.pairedNow else { return }
        journey.record(.recovery(.restartPairing))
        model.pairingFailed(.cancelled, cancellationSource: .restart)
        work?.cancel()
        stage = .preparingPairing
        work = Task {
            await model.cancelPairing()
            guard !Task.isCancelled, stage == .preparingPairing, !model.pairedNow else { return }
            guard phase == .active else { stage = .pair; return }
            retryWaitingPairing()
        }
    }

    private func retryWaitingPairing() {
        // Reuse a live route. A disconnected route needs the normal consent check.
        if simulatedVPN || model.localConnection.status == .connected {
            pair()
        } else {
            begin(forcePair: true, refreshed: true)
        }
    }

    private func pair() {
        guard stage != .pairing else { return }
        handoff = SetupJourney.Handoff()
        journey.record(.step(.pairing))
        stage = .pairing
        guard model.canStart else { journey.record(.blocked(.busy)); fail("Please wait a moment and try again.",pair:true); return }
        let hosts = PairingHostLabel.hosts(in: nearbyHosts)
        work = Task {
            // Freeze the advertised name and the Settings instructions together.
            var name = PairingHostLabel.base
            if !hosts.isEmpty, let own = try? await model.pairingServiceName() {
                name = PairingHostLabel.choose(ownService: own, hosts: hosts)
            }
            guard !Task.isCancelled, stage == .pairing else { return }
            if name != model.pairingHostName {
                try? await model.restartPhoneDiscovery(hostName: name)
            }
            guard !Task.isCancelled, stage == .pairing else { return }
            guard model.canStart, model.pairingHostName == name else {
                journey.record(.blocked(.busy))
                fail("Please wait a moment and try again.", pair:true)
                return
            }
            model.startPairing(journey:journey)
            while model.pairing {
                guard !Task.isCancelled else { return }
                if model.pairingAttempt?.expired() == true {
                    model.pairingFailed(.timedOut)
                    await model.cancelPairing()
                    break
                }
                do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            guard model.pairedNow, let selected = model.justPairedDevice else {
                // A lost acknowledgement can leave a usable record. Re-enter normal
                // discovery first instead of forcing a second pairing over it.
                if model.needsPairingSaveRecovery {
                    let reason: SetupJourney.Reason = switch model.pairingAttempt?.failure {
                    case .backgroundDenied: .backgroundDenied
                    case .backgroundExpired: .backgroundExpired
                    default: .pairingRejected
                    }
                    journey.record(.blocked(reason))
                    fail("SkyPhone couldn’t confirm the pairing was saved. Keep this iPhone unlocked and tap Try again to check for a saved pairing.")
                    return
                }
                switch model.pairingAttempt?.failure {
                case .deviceLocked:
                    journey.record(.blocked(.deviceLocked))
                    stage = .expired
                case .backgroundDenied, .backgroundExpired:
                    let denied = model.pairingAttempt?.failure == .backgroundDenied
                    journey.record(.blocked(denied ? .backgroundDenied : .backgroundExpired))
                    // Only replace a waiting attempt, never a pending keychain write.
                    guard model.pairingAttempt?.canRetryPairing == true else {
                        fail("Pairing was interrupted. Try pairing again.",pair:true)
                        return
                    }
                    stage = .expired
                case .timedOut:
                    journey.record(.blocked(model.pairingAttempt?.phase == .starting ? .advertisingTimeout : .pairingTimeout))
                    if model.pairingAttempt?.canRetryPairing == true { stage = .expired; return }
                    fail(model.pairingAttempt?.phase == .starting
                         ? String(localized: "SkyPhone couldn’t start pairing. Check Wi-Fi and Local Network access, then try again.")
                         : String(localized: "Pairing timed out. Retry pairing, then select \(model.pairingHostName) again in Developer Mode."),pair:true)
                case .connectionLost, .secureConnectionFailed:
                    journey.record(.blocked(model.pairingAttempt?.failure == .connectionLost ? .connectionLost : .secureConnectionFailed))
                    fail(String(localized: "The connection closed before pairing finished. Keep Wi-Fi on and select \(model.pairingHostName) again."),pair:true)
                case .incorrectCode:
                    journey.record(.blocked(.incorrectCode))
                    fail(String(localized: "Pairing wasn’t approved. Select \(model.pairingHostName) again and approve the request."),pair:true)
                default:
                    explain(String(localized: "Pairing didn’t finish. Retry pairing and select \(model.pairingHostName) again in Developer Mode."),pair:true)
                }
                return
            }
            // The old rejection no longer applies once a replacement is saved.
            if recovery == .pairAgain { recovery = .verification }
            await find(selected, justPaired:true)
        }
    }

    private func find(_ selected: DeviceSummary, prepareImage: Bool = false, justPaired: Bool = false) async {
        preparationStep = nil
        missingImage = nil
        phoneCheck = nil
        let source: SetupJourney.ConnectionSource = prepareImage ? .preparation : (justPaired ? .newPairing : .saved)
        connectionSource = source
        preparingImage = prepareImage
        defer {
            preparingImage = false
        }
        journey.record(.step(.finding))
        if prepareImage { journey.record(.step(.prepare)) }
        while model.backgrounded {
            do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
        }
        stage = .finding
        do {
            try Task.checkCancellation()
            try await model.waitForPhone(selected, preparingImage:prepareImage, savedPairing:source == .saved, check: { check in
                phoneCheck = check
                journey.record(.step(check.diagnosticStep))
            }) { step in
                phoneCheck = nil
                preparationStep = step
                journey.record(.step(step.diagnosticStep))
            }
            guard !Task.isCancelled else { return }
            if justPaired { model.pairingAdvanced(.ready) }
            journey.record(.step(.ready))
            returning = true
            recovery = .none
            stage = .ready
            return
        } catch let issue as DiscoveryIssue {
            guard !Task.isCancelled else { return }
            if justPaired { model.pairingFailed(.connectionFailed) }
            if let step = PhoneSetupRecovery(issue:issue) { recovery = step }
            let reason: SetupJourney.Reason = switch issue {
            case .localNetworkDenied: .localNetworkDenied
            case .vpnDisconnected: .vpnFailed
            case .verificationRejected: .authenticationFailed
            case .verificationFailed: .secureConnectionFailed
            case .browserStopped: .discoveryUnavailable
            case .noResponse: source.discoveryFailure
            }
            journey.record(.blocked(reason))
            fail(issue.guidance, settings:issue == .localNetworkDenied || issue == .noResponse,
                 pair:issue == .verificationRejected)
            return
        } catch GlideReconnectError.busy {
            if justPaired { model.pairingFailed(.connectionFailed) }
            journey.record(.blocked(.busy))
            // The active preparation owns its connection and consent.
            fail("Phone control is busy. Wait for preparation to finish and try again.")
            return
        } catch {
            guard !Task.isCancelled else { return }
        }
        let failure = model.lastFailure
        if failure == nil, let check = phoneCheck, check != .discovery {
            if justPaired { model.pairingFailed(.connectionFailed) }
            journey.record(.blocked(check.failure))
            fail(String(localized: "\(check.title) timed out. \(check.recovery)"), settings:true)
            if model.hasSession || model.connecting { await model.stop() }
            return
        }
        if model.hasSession || model.connecting { await model.stop() }
        guard !Task.isCancelled else { return }
        let disclosure = String(localized: "SkyPhone downloads Apple’s developer image (21 MB) from GitHub or jsDelivr, verifies it, and sends device identifiers to Apple for signing. If an old image is registered but no longer mounted, SkyPhone replaces it.")
        // Discovery precedes connect(), which resets lastFailure. An earlier
        // attempt's transport error cannot explain this discovery timeout.
        if phoneCheck == .discovery {
            if justPaired { model.pairingFailed(.connectionFailed) }
            journey.record(.blocked(source.discoveryFailure))
            let hint = source == .saved
                ? String(localized: "If you removed SkyPhone in Developer Mode, tap Pair again. Otherwise, check Wi-Fi and Local Network access and try again.")
                : PhoneCheck.discovery.recovery
            fail(String(localized: "SkyPhone couldn’t find your paired iPhone. \(hint)"), settings:true)
            return
        }
        if let step = preparationStep,
           offersPhonePreparation(failure) ||
           failure == .connectionLost || failure == .deviceOffline || failure == nil {
            missingImage = selected
            journey.record(.blocked(step.diagnosticFailure))
            fail(step.activity + "\n" + step.recovery + "\n\n" + disclosure)
            return
        }
        if offersPhonePreparation(failure) {
            if justPaired { model.pairingFailed(.developerImage) }
            journey.record(.blocked(failure == .developerImageIncompatible ? .imageIncompatible : .imageRequired))
            missingImage = selected
            let reason = failure == .developerImageIncompatible
                ? String(localized: "SkyPhone couldn’t start screen and touch control. Tap Prepare iPhone to check for an existing image first.")
                : String(localized: "Prepare “\(selected.name)” for screen and touch control.")
            fail(reason + " " + disclosure)
            return
        }
        if justPaired { model.pairingFailed(.connectionFailed) }
        explain("SkyPhone couldn’t reach this iPhone. Keep Wi-Fi on, unlock your phone and check Local Network in SkyPhone’s settings.",settings:true)
    }

    private func fail(_ text:String,settings:Bool = false,pair:Bool = false) {
        issue = text; openSettings = settings; retryPair = pair; stage = .failed
    }

    private func explain(_ fallback:String,settings:Bool = false,pair:Bool = false) {
        let reason: SetupJourney.Reason = switch model.lastFailure {
        case .localNetworkDenied: .localNetworkDenied
        case .developerModeDisabled: .developerModeDisabled
        case .connectionLost: .connectionLost
        case .secureConnectionFailed: .secureConnectionFailed
        case .deviceOffline: .deviceOffline
        case .deviceLocked: .deviceLocked
        case .deviceBusy: .busy
        case .developerImageUnavailable: .imageRequired
        case .developerImageIncompatible: .imageIncompatible
        case .needsPairing: .needsPairing
        case .pairingTimedOut: .pairingTimeout
        case .pairingRejected: .pairingRejected
        case .incorrectPairingCode: .incorrectCode
        case .corruptPairingRecord: .corruptRecord
        case .peerAuthenticationFailed: .authenticationFailed
        case .decoderFailed, .mediaStalled: .mediaFailed
        default: pair ? .pairingFailed : .phoneUnreachable
        }
        journey.record(.blocked(reason))
        switch model.lastFailure {
        case .localNetworkDenied: fail("Turn on Local Network for SkyPhone, then come back and try again.",settings:true)
        case .developerModeDisabled:
            modeDisabled = true
            stage = .welcome
        case .deviceLocked: fail("Unlock this iPhone and try again.")
        case .deviceBusy: fail("End any other phone control session, then try again.")
        case .secureConnectionFailed where phoneCheck == .firstFrame:
            fail("Your pairing is saved. SkyPhone connected but couldn’t receive the first screen image. Keep this iPhone unlocked with Wi-Fi on and tap Try again.")
        case .secureConnectionFailed where phoneCheck == .connection:
            fail("Your pairing is saved. SkyPhone found this iPhone but couldn’t open a secure connection. Keep Wi-Fi on, unlock this iPhone and tap Try again.")
        case .developerImageUnavailable,.developerImageIncompatible:
            fail("Your pairing is saved. Reopen Phone control and tap Reconnect to check this iPhone’s developer image.")
        case .needsPairing,.pairingTimedOut,.pairingRejected,.incorrectPairingCode,.corruptPairingRecord,.peerAuthenticationFailed:
            fail(String(localized: "Start pairing again. Select \(model.pairingHostName) in Developer Mode and approve the request."),pair:true)
        case .decoderFailed,.mediaStalled: fail("Hold this iPhone upright, unlock it and try again.")
        default: fail(fallback,settings:settings,pair:pair)
        }
    }
}

private extension View {
    func card() -> some View {
        padding(20).frame(maxWidth:.infinity).background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:24))
            .shadow(color:.blue.opacity(0.07),radius:16,y:6)
    }
}

private extension PreparationStep {
    var diagnosticStep: SetupJourney.Step {
        switch self {
        case .connecting: .connectingImage
        case .checking: .checkingImage
        case .download: .download
        case .verify: .verify
        case .identifiers: .identifiers
        case .signing: .signing
        case .transfer: .transfer
        case .confirm: .confirm
        case .controls: .controls
        }
    }

    // The last observed phase localizes the failure, not necessarily its root cause.
    var diagnosticFailure: SetupJourney.Reason {
        switch self {
        case .connecting: .phoneUnreachable
        case .checking: .imageCheckFailed
        case .download: .downloadFailed
        case .verify: .verificationFailed
        case .identifiers: .deviceCheckFailed
        case .signing: .signingFailed
        case .transfer: .transferFailed
        case .confirm: .confirmationFailed
        case .controls: .controlsFailed
        }
    }
}

private extension PhoneCheck {
    var diagnosticStep: SetupJourney.Step {
        switch self {
        case .discovery: .locating
        case .connection: .opening
        case .firstFrame: .firstFrame
        case .freshFrame: .freshFrame
        case .touch: .touch
        case .controls: .controlGate
        }
    }

    var failure: SetupJourney.Reason {
        switch self {
        case .discovery: .discoveryStalled
        case .connection: .connectionStalled
        case .firstFrame: .firstFrameStalled
        case .freshFrame: .staleFrame
        case .touch: .touchStalled
        case .controls: .controlsStalled
        }
    }
}
