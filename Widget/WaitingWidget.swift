import WidgetKit
import SwiftUI
import AppIntents

// "Needs my reply": Claude Code sessions on the PC that stopped to wait for the owner.
// The list comes from the PC (/api/waiting) the same way the app reads it: directly, or sealed
// through the relay. The sign-in is the app's own, read from the shared Keychain group.

struct WaitingItem: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var why: String
    var at: Double
    var date: Date { Date(timeIntervalSince1970: at / 1000) }
    var link: URL { URL(string: "codebypass://s/\(id)") ?? URL(string: "codebypass://list")! }
}

struct WaitingReply: Codable {
    var at: Double
    var items: [WaitingItem]
    var date: Date { Date(timeIntervalSince1970: at / 1000) }
}

struct WaitingEntry: TimelineEntry {
    enum Status { case ok, offline, signedOut }
    var date: Date
    var reply: WaitingReply?
    var status: Status
    var items: [WaitingItem] { reply?.items ?? [] }

    static var sample: WaitingEntry {
        let now = Date().timeIntervalSince1970 * 1000
        return WaitingEntry(date: Date(), reply: WaitingReply(at: now, items: [
            WaitingItem(id: "1", title: "Weekly sales report", why: "Email it each Monday, or just save it to the shared folder?", at: now - 6 * 60_000),
            WaitingItem(id: "2", title: "Fix checkout rounding", why: "Shall I push the fix now?", at: now - 48 * 60_000),
            WaitingItem(id: "3", title: "Upgrade dependencies", why: "Update the two major versions too?", at: now - 190 * 60_000),
        ]), status: .ok)
    }
}

enum WaitingSource {
    private static let key = "lastWaiting"

    static func saved() -> WaitingReply? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(WaitingReply.self, from: $0) }
    }

    static func load() async -> WaitingEntry {
        guard API.shared.isConfigured else {
            UserDefaults.standard.removeObject(forKey: key)
            return WaitingEntry(date: Date(), reply: nil, status: .signedOut)
        }
        do {
            // At home or away? Settled first, so a widget's few seconds are not spent on a dead address.
            await Transport.shared.refresh(force: true)
            var req = try API.shared.request("/api/waiting")
            req.timeoutInterval = 12
            let (data, status) = try await API.shared.send(req)
            if status == 401 { throw APIError.signedOut }
            guard status == 200 else { throw APIError.server("Server said \(status)") }
            let reply = try JSONDecoder().decode(WaitingReply.self, from: data)
            UserDefaults.standard.set(data, forKey: key)
            return WaitingEntry(date: Date(), reply: reply, status: .ok)
        } catch APIError.signedOut {
            UserDefaults.standard.removeObject(forKey: key)
            return WaitingEntry(date: Date(), reply: nil, status: .signedOut)
        } catch {
            return WaitingEntry(date: Date(), reply: saved(), status: .offline)
        }
    }
}

struct WaitingProvider: TimelineProvider {
    func placeholder(in context: Context) -> WaitingEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (WaitingEntry) -> Void) {
        if context.isPreview { return completion(.sample) }
        Task { completion(await WaitingSource.load()) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WaitingEntry>) -> Void) {
        Task {
            let entry = await WaitingSource.load()
            // The PC also nudges the app when the list changes; this is the fallback.
            completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(15 * 60))))
        }
    }
}

// Tapping the arrow reloads: the system asks for a new timeline once this returns.
struct RefreshWaitingIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh waiting sessions"
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult { .result() }
}

// MARK: - Views

private let accent = Color(red: 0.85, green: 0.47, blue: 0.34)
// Plain colours inside links: .secondary there takes the link tint.
private let quiet = Color.white.opacity(0.62)
private let ground = Color(red: 0.12, green: 0.118, blue: 0.114)

private func ago(_ d: Date, from now: Date) -> String {
    let m = max(0, Int(now.timeIntervalSince(d) / 60))
    if m < 60 { return "\(max(1, m))m" }
    return m < 1440 ? "\(m / 60)h" : "\(m / 1440)d"
}

struct WaitingView: View {
    @Environment(\.widgetFamily) private var family
    let entry: WaitingEntry

    private var n: Int { entry.items.count }
    private var known: Bool { entry.reply != nil }

    var body: some View {
        switch family {
        case .accessoryInline: inline
        case .accessoryCircular: circular
        case .accessoryRectangular: rectangular
        case .systemSmall: small
        case .systemLarge: list(rows: 5, lines: 2)
        default: list(rows: 2, lines: 1)
        }
    }

    // MARK: Lock Screen

    private var inline: some View {
        Label(known ? (n == 0 ? "Claude: all clear" : "\(n) need\(n == 1 ? "s" : "") a reply") : "Claude: no link", systemImage: "bubble.left.fill")
    }

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: known && n == 0 ? "checkmark" : "bubble.left.fill").font(.system(size: n == 0 && known ? 20 : 13, weight: .semibold))
                if !known { Text("–").font(.system(size: 20, weight: .semibold)) }
                else if n > 0 { Text("\(n)").font(.system(size: 22, weight: .semibold).monospacedDigit()) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(known ? "\(n) Claude sessions need a reply" : "Can't reach your PC")
        .widgetURL(entry.items.count == 1 ? entry.items[0].link : URL(string: "codebypass://list"))
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let first = entry.items.first {
                Text("\(n) need\(n == 1 ? "s" : "") a reply").font(.headline).widgetAccentable()
                Text(first.title).font(.subheadline).lineLimit(1)
                Text(first.why).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text("Claude Code").font(.headline).widgetAccentable()
                Text(emptyText).font(.subheadline).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(entry.items.first?.link ?? URL(string: "codebypass://list"))
    }

    // MARK: Home Screen

    private var small: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Text(known ? "\(n)" : "–").font(.system(size: 44, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(n > 0 ? accent : .white).widgetAccentable()
                Spacer(minLength: 4)
                refresh(.topTrailing)
            }
            if n > 0 { Text(n == 1 ? "needs a reply" : "need a reply").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary) }
            Spacer(minLength: 6)
            if let first = entry.items.first {
                Text(first.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                stamp(first)
            } else {
                Text(emptyText).font(.system(size: 13)).lineLimit(3)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // A small widget is one tap target: the newest one waiting.
        .widgetURL(entry.items.first?.link ?? URL(string: "codebypass://list"))
    }

    private func list(rows: Int, lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(n == 0 ? "Claude Code" : "\(n) need\(n == 1 ? "s" : "") a reply")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(n > 0 ? accent : .white).widgetAccentable()
                if entry.status == .offline { offlineNote }
                Spacer(minLength: 4)
                if n > rows { Text("+\(n - rows) more").font(.system(size: 12)).foregroundStyle(.secondary) }
                refresh(.trailing)
            }
            if n == 0 {
                VStack(spacing: 6) {
                    Image(systemName: entry.status == .ok ? "checkmark.circle" : "wifi.slash").font(.system(size: 26)).foregroundStyle(.secondary)
                    Text(emptyText).font(.system(size: 14)).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(entry.items.prefix(rows)) { item in
                        Link(destination: item.link) { row(item, lines: lines) }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(URL(string: "codebypass://list"))
    }

    private func row(_ item: WaitingItem, lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Spacer(minLength: 0)
                Text(ago(item.date, from: entry.date)).font(.system(size: 12).monospacedDigit()).foregroundStyle(quiet)
            }
            Text(item.why).font(.system(size: 13)).foregroundStyle(quiet).lineLimit(lines).multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, minHeight: lines > 1 ? 58 : 44, maxHeight: lines > 1 ? 62 : 50, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func stamp(_ item: WaitingItem) -> some View {
        HStack(spacing: 4) {
            Text(ago(item.date, from: entry.date) + " ago")
            if entry.status == .offline { Image(systemName: "wifi.slash").accessibilityLabel("PC not reachable") }
        }
        .font(.system(size: 12)).foregroundStyle(.secondary)
    }

    // The list on show is the last one the PC sent, so say how old it is.
    private var offlineNote: some View {
        HStack(spacing: 3) {
            Image(systemName: "wifi.slash")
            if let d = entry.reply?.date { Text(ago(d, from: entry.date) + " old") }
        }
        .font(.system(size: 12)).foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private func refresh(_ align: Alignment) -> some View {
        Button(intent: RefreshWaitingIntent()) {
            Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: 32, height: 28, alignment: align).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Refresh")
    }

    private var emptyText: String {
        switch entry.status {
        case .ok: return "Nothing needs a reply"
        case .offline: return "Can't reach your PC"
        case .signedOut: return "Open CodeBypass to connect your PC"
        }
    }
}

struct WaitingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "waiting", provider: WaitingProvider()) { entry in
            WaitingView(entry: entry)
                .containerBackground(ground, for: .widget)
                .environment(\.colorScheme, .dark)
        }
        .configurationDisplayName("Needs a reply")
        .description("Claude Code sessions on your PC that are waiting for you.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

@main
struct CodeBypassWidgets: WidgetBundle {
    var body: some Widget { WaitingWidget() }
}
