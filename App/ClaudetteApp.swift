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
        return true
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
        completionHandler(.newData)
    }

    // Banner while the app is open, unless that session is already on screen.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let sid = notification.request.content.userInfo["sid"] as? String
        let showing = await MainActor.run { Store.shared.path.last }
        return sid != nil && sid == showing ? [] : [.banner, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if let sid = response.notification.request.content.userInfo["sid"] as? String {
            await MainActor.run { Store.shared.open(sid) }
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
                        .navigationDestination(for: String.self) { SessionView(id: $0).id($0) } // fresh view state per session: a notification tap never shows another session's draft
                }
            } else {
                SetupView()
            }
        }
        .background(Theme.bg.ignoresSafeArea())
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
