import SwiftUI
import UserNotifications

struct NotificationSetup: View {
    let finish: () -> Void
    @State private var requesting = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bannerArrived = false

    var body: some View {
        ScrollView {
            VStack(spacing:24) {
                example
                VStack(spacing:12) {
                    Text("A little help? 👋")
                        .font(.largeTitle.bold()).tracking(-0.7).accessibilityAddTraits(.isHeader)
                    Text("Get replies and help requests while you’re in another app. To see them during Focus, allow Time Sensitive notifications in your Focus settings.")
                        .foregroundStyle(.secondary).lineSpacing(3)
                        .fixedSize(horizontal:false,vertical:true)
                }
                .multilineTextAlignment(.center).padding(.horizontal,12)
            }.frame(maxWidth:480).padding(24).frame(maxWidth:.infinity)
        }
        .safeAreaInset(edge:.bottom) {
            Button {
                requesting = true
                Task {
                    _ = try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])
                    finish()
                }
            } label: {
                Text("Continue").font(.headline).frame(maxWidth:.infinity,minHeight:56)
                    .foregroundStyle(.white).background(Color(red:0.14,green:0.35,blue:0.88),in:RoundedRectangle(cornerRadius:20))
            }
            .disabled(requesting).frame(maxWidth:480).padding(.horizontal,24).padding(.vertical,12)
        }
        .navigationTitle("Notifications").navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(requesting)
    }

    private var example: some View {
        let visible = reduceMotion || bannerArrived
        return VStack(spacing:14) {
            HStack(spacing:12) {
                Image("SkydiveIcon").resizable().frame(width:42,height:42)
                    .clipShape(RoundedRectangle(cornerRadius:10)).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:3) {
                    HStack(alignment:.firstTextBaseline) {
                        Text(SessionActivity.alertTitle(for:.help)).font(.subheadline.bold())
                        Spacer(minLength:4)
                        Text("now").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("I’m stuck! Can you sign in to the app so I can keep going?")
                        .font(.subheadline)
                }.fixedSize(horizontal:false,vertical:true)
            }
            .padding(14).background(.regularMaterial,in:RoundedRectangle(cornerRadius:24))
            .shadow(color:.blue.opacity(0.16),radius:10,y:5)
            .accessibilityElement(children:.combine)
            .visualEffect { content, geometry in
                content.offset(y:visible ? 0 : -geometry.size.height - 64)
            }
            Text("Example notification").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
        }
        .padding(.horizontal,12).padding(.vertical,42)
        .background { Image("LaunchSky").resizable().scaledToFill() }
        .clipShape(RoundedRectangle(cornerRadius:32))
        .task {
            guard !bannerArrived else { return }
            if reduceMotion { bannerArrived = true; return }
            // Let the setup screen settle before the example arrives.
            do { try await Task.sleep(for:.milliseconds(550)) } catch { return }
            withAnimation(.spring(duration:0.55,bounce:0.2)) { bannerArrived = true }
        }
    }
}

extension View {
    func notificationExplanation(isPresented: Binding<Bool>, onContinue: @escaping () -> Void) -> some View {
        alert("Know when SkyPhone needs your help", isPresented:isPresented) {
            Button("Continue", action:onContinue)
        } message: {
            Text("If SkyPhone can’t finish a task or needs you to step in, it can notify you right away, even when you’re in another app.")
        }
    }
}

struct SessionNotifications: View {
    static let preference = "skyphone.alwaysNotify"
    private static let testNotificationID = "skyphone-test"
    static var preferred: Bool { UserDefaults.standard.object(forKey:preference) as? Bool ?? true }

    static func canShowBanner(_ settings: UNNotificationSettings) -> Bool {
        settings.authorizationStatus == .authorized && settings.alertSetting == .enabled && settings.alertStyle != .none
    }

    @AppStorage(Self.preference) private var enabled = true
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var explainNotifications = false
    @State private var pendingTest = false
    @State private var blocked = false
    @State private var requestID: UUID?
    @State private var message = ""
    @State private var testNeedsCheck = false

    var body: some View {
        List {
            Section {
                Toggle("Session notifications", isOn: Binding(
                    get: { enabled },
                    set: { value in
                        if value { request(test:false) }
                        else { enabled = false }
                    }
                ))
                Button("Send test notification") { request(test:true) }
                if !message.isEmpty { Text(LocalizedStringKey(message)).font(.subheadline) }
            } footer: {
                Text("Only the latest reply or help request stays in Notification Center. It clears when you return to SkyPhone or the session ends. Previews may appear on your Lock Screen. Turn this off for Live Activity alerts only.")
            }
            .disabled(requestID != nil)
            .task(id:requestID) {
                guard let id = requestID else { return }
                do { try await Task.sleep(for:.seconds(15)) } catch { return }
                guard requestID == id else { return }
                requestID = nil
                message = "Still waiting for iOS. Check notification permissions in Settings, then try again."
                blocked = true
            }
            if blocked {
                Section {
                    Button("Open notification settings") {
                        if let url = URL(string:UIApplication.openNotificationSettingsURLString) {
                            openURL(url)
                        }
                    }
                } header: {
                    Text("Allow notifications and turn on Banners in Settings.")
                }
            }
        }
        .notificationExplanation(isPresented:$explainNotifications) {
            request(test:pendingTest, explained:true)
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .task(id:phase) {
            guard phase == .active else { return }
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard !Task.isCancelled else { return }
            blocked = settings.authorizationStatus != .notDetermined && !Self.canShowBanner(settings)
            guard testNeedsCheck else { return }
            let pending = await center.pendingNotificationRequests()
            guard !Task.isCancelled, !pending.contains(where: { $0.identifier == Self.testNotificationID }) else { return }
            let delivered = await center.deliveredNotifications()
            guard !Task.isCancelled, requestID == nil else { return }
            testNeedsCheck = false
            if delivered.contains(where: { $0.request.identifier == Self.testNotificationID }) {
                message = "The test reached Notification Center. If you didn’t see a banner and Focus is on, allow SkyPhone in Settings → Focus → your active Focus → Apps."
            } else {
                message = "The test wasn’t found in Notification Center. You can turn off Session notifications to use Live Activity alerts."
            }
        }
    }

    private func request(test: Bool, explained: Bool = false) {
        let id = UUID()
        requestID = id
        message = ""
        testNeedsCheck = false
        Task {
            defer { if requestID == id { requestID = nil } }
            let center = UNUserNotificationCenter.current()
            do {
                if !explained {
                    let current = await center.notificationSettings()
                    guard requestID == id else { return }
                    if current.authorizationStatus == .notDetermined {
                        pendingTest = test
                        explainNotifications = true
                        return
                    }
                }
                let allowed = try await center.requestAuthorization(options:[.alert,.sound])
                let settings = await center.notificationSettings()
                guard requestID == id else { return }
                blocked = !allowed || !Self.canShowBanner(settings)
                guard !blocked else { return }
                guard test else { enabled = true; return }
                let content = UNMutableNotificationContent()
                content.interruptionLevel = .timeSensitive
                content.title = String(localized: "SkyPhone")
                content.body = String(localized: "Your test notification arrived.")
                content.sound = .default
                center.removeDeliveredNotifications(withIdentifiers:[Self.testNotificationID])
                try await center.add(UNNotificationRequest(
                    identifier:Self.testNotificationID, content:content,
                    trigger:UNTimeIntervalNotificationTrigger(timeInterval:5,repeats:false)
                ))
                guard requestID == id else { return }
                testNeedsCheck = true
                message = "Switch to another app now. The test is scheduled for 5 seconds from now."
            } catch {
                guard requestID == id else { return }
                message = "Couldn’t set up notifications. Try again."
            }
        }
    }
}
