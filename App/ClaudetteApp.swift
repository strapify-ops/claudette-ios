import SwiftUI
import UserNotifications
import CoreSpotlight
import WidgetKit

@main
struct ClaudetteApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = Store.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

enum Theme {
    static let accent = Color(red: 0.85, green: 0.47, blue: 0.34)   // #d97757
    static let bg = Color(red: 0.12, green: 0.118, blue: 0.114)     // #1f1e1d
    static let card = Color(red: 0.17, green: 0.165, blue: 0.16)
    static let userBubble = Color(red: 0.26, green: 0.25, blue: 0.24)
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Store.shared.begin()     // what was on its way goes on, also when iOS starts the app unseen
        return true
    }

    // iOS finished sending something while the app was closed.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        Outbox.shared.finished = completionHandler
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { await Store.shared.sendPushToken(hex) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Task { @MainActor in Store.shared.pushNote = "Push not registered: \(error.localizedDescription)" }
    }

    // Every push from the PC, shown or silent, means the waiting list may have changed.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        WidgetCenter.shared.reloadAllTimelines()
        let sid = userInfo["sid"] as? String
        Task {
            if let sid { await DetailStore.fetch(sid) }
            await Outbox.shared.tick()
            completionHandler(.newData)
        }
    }

    // Banner while the app is open, unless that session is already on screen.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let info = notification.request.content.userInfo
        let sid = info["sid"] as? String, job = info["job"] as? String
        let here = await MainActor.run { () -> Bool in
            guard let p = Store.shared.path.last else { return false }
            return p == sid || Store.shared.started[p] == sid && sid != nil || p == OutJob.newRoute + (job ?? "-")
        }
        return here ? [] : [.banner, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let sid = info["sid"] as? String, job = info["job"] as? String
        await MainActor.run {
            let s = Store.shared
            if let sid, !sid.hasPrefix(OutJob.newRoute) { s.open(sid) }
            // A session that never started: to its red message, when it is still there.
            else if let p = [sid, job.map { OutJob.newRoute + $0 }].compactMap({ $0 }).first(where: { s.outgoing[$0]?.isEmpty == false }) { s.open(p) }
            else { s.path = [] }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var store: Store
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if store.configured {
                NavigationStack(path: $store.path) {
                    SessionListView()
                        .navigationDestination(for: String.self) { SessionView(route: $0).id($0) } // fresh view state per session: a notification tap never shows another session's draft
                }
            } else {
                SetupView()
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .alert("Something went wrong", isPresented: Binding(get: { store.trouble != nil }, set: { if !$0 { store.trouble = nil } })) { Button("OK") {} } message: { Text(store.trouble ?? "") }
        .environment(\.openURL, OpenURLAction { store.follow($0) ? .handled : .systemAction })
        .onChange(of: phase) { _, p in
            // Covered for a moment (a prompt, Control Center) is not away: a load on its way goes on.
            if p == .active { store.resume() } else if p == .background { store.background() }
        }
        .onAppear { store.foreground() }
        // The iPhone Camera app opens a scanned pairing code here.
        .onOpenURL { url in
            guard url.scheme == "codebypass" else { return }
            // The widget: one session (codebypass://s/<id>), or the list.
            if url.host == "s" { if store.configured { store.open(url.lastPathComponent) }; return }
            if url.host == "list" { store.path = []; return }
            guard !store.configured else { return }
            store.pendingPairLink = url.absoluteString
        }
        // A session picked from Spotlight search.
        .onContinueUserActivity(CSSearchableItemActionType) { a in
            if let id = a.userInfo?[CSSearchableItemActivityIdentifier] as? String { store.open(id) }
        }
    }
}
