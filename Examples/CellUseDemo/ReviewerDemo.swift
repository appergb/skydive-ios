import SwiftUI

struct ReviewerDemo: View {
    @Bindable var model: ProbeModel
    @Environment(\.dismiss) private var dismiss
    @State private var phoneSetup = false
    @State private var stopping = false

    var body: some View {
        NavigationStack {
            List {
                Section("Practice session") {
                    NavigationLink("Try a sample voice command") {
                        ReviewerPracticeSession()
                    }
                    Text("See how a session listens, acts, and shows a reply with a scripted calculator example. This walkthrough uses sample data.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Live checks on this iPhone") {
                    NavigationLink("Test microphone") {
                        MicrophoneCheck()
                    }
                    NavigationLink("Test screen and touch") {
                        ReviewerPhoneCheck(model: model) {
                            phoneSetup = true
                        }
                    }
                    .accessibilityIdentifier("reviewer.phoneCheck")
                    Text("The microphone check runs on this device. The screen and touch check requires a paired physical iPhone in Developer Mode and taps only a target inside this app.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Full SkyPhone session") {
                    Text("From the home screen, connect an account with access to Skydive on ChatGPT to test live AI, streaming, and control across apps.")
                }
            }
            .navigationTitle("Reviewer demo")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: close).disabled(stopping)
                }
            }
            .sheet(isPresented: $phoneSetup) {
                NavigationStack { PhoneSetup(model: model) }
            }
        }
        .interactiveDismissDisabled()
    }

    private func close() {
        guard !stopping else { return }
        stopping = true
        Task {
            if model.initialized || model.hasSession || model.localConnection.status == .connected {
                await model.stop()
                model.localConnection.disconnect()
            }
            dismiss()
        }
    }
}

private struct ReviewerPhoneCheck: View {
    @Bindable var model: ProbeModel
    let openSetup: () -> Void
    @State private var target = ProbeTargetControl()

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                #if targetEnvironment(simulator)
                ContentUnavailableView("Physical iPhone required", systemImage: "iphone",
                    description: Text("Try the sample voice command in the simulator. Pairing, screen capture, and touch need a real iPhone."))
                #else
                if model.phoneReady {
                    Text(model.challenge)
                        .font(.system(size: 30, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .accessibilityLabel("Screen verification marker: \(model.challenge)")
                    ProbeTargetButton(control: target, activated: model.selfTapPassed) {
                        model.testTargetActivated()
                    }.frame(height: 54)
                    Button("Run screen and touch check") { model.runSelfTap(target: target) }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.testing)
                    Text("Keep this page in view and let the app tap the target.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text(LocalizedStringKey(model.message)).accessibilityIdentifier("reviewer.phoneResult")
                } else {
                    Text("Follow Phone setup to connect this iPhone, then return here.")
                    Button("Open phone setup", action: openSetup).buttonStyle(.borderedProminent)
                }
                #endif
            }.padding(24).frame(maxWidth: .infinity)
        }
        .multilineTextAlignment(.center)
        .navigationTitle("Screen and touch")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ReviewerPracticeSession: View {
    @State private var state = Phase.idle

    private enum Phase {
        case idle, listening, paused, reply, finished
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Label("Scripted practice session", systemImage: "play.rectangle")
                    .font(.headline).foregroundStyle(.secondary)
                switch state {
                case .idle:
                    Text("Practice the session controls without signing in or sharing your screen or microphone.")
                    Button("Start practice session") { state = .listening }.buttonStyle(.borderedProminent)
                case .listening:
                    Text("Listening").font(.title.bold())
                    Button("Play sample request: Enter seven in Calculator") { state = .reply }
                        .buttonStyle(.borderedProminent)
                    Button("Pause practice") { state = .paused }
                case .paused:
                    Text("Paused").font(.title.bold())
                    Button("Resume practice") { state = .listening }.buttonStyle(.borderedProminent)
                case .reply:
                    Text("7").font(.system(size: 72, weight: .light, design: .monospaced))
                        .accessibilityLabel("Sample calculator result: seven")
                    Text("Sample reply: I entered seven in Calculator.")
                    Button("Try sample again") { state = .listening }
                case .finished:
                    Text("Practice session ended").font(.title.bold())
                    Button("Start over") { state = .idle }
                }
                if state == .listening || state == .paused || state == .reply {
                    Button("End practice", role: .destructive) { state = .finished }
                }
            }.padding(24).frame(maxWidth: .infinity)
        }
        .multilineTextAlignment(.center)
        .navigationTitle("Sample voice command")
        .navigationBarTitleDisplayMode(.inline)
    }
}
