import SwiftUI

// Plan usage, like the desktop's usage rings: a small ring in the top bar showing the most-used
// limit; tap it for every limit with its reset time (Melbourne).
struct UsageLimit: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var pct: Double
    var resetsAt: String?

    var resetDate: Date? {
        guard let r = resetsAt else { return nil }
        return MsgTime.parse(r) ?? ISO8601DateFormatter().date(from: String(r.prefix(19)) + "Z")
    }
    // Length of the limit's window: weekly limits run 7 days, the session limit 5 hours.
    var window: TimeInterval? {
        if id.hasPrefix("seven_day") { return 7 * 86400 }
        if id.hasPrefix("five_hour") { return 5 * 3600 }
        return nil
    }
    // Share of the window already gone (0-1), so usage can be read against the clock.
    var elapsed: Double? {
        guard let w = window, let d = resetDate else { return nil }
        return min(1, max(0, 1 - d.timeIntervalSinceNow / w))
    }
    // Where usage lands at reset if the rest of the window goes at the same rate.
    var projected: Double? {
        guard let e = elapsed, e > 0.02 else { return nil }
        return pct / e
    }
}
struct UsageReply: Codable { var limits: [UsageLimit]?; var error: String?; var stale: Bool?; var note: String? }   // stale: an old reading, and why

extension API {
    func usage() async throws -> UsageReply {
        let (d, _) = try await send(try request("/api/usage"))
        return try JSONDecoder().decode(UsageReply.self, from: d)
    }
}

struct UsageRing: View {
    var pct: Double
    var pace: Double? = nil   // share of the window gone, 0-1: a tick on the ring
    var size: CGFloat = 26
    var line: CGFloat = 3.5
    var color: Color { pct >= 90 ? .red : pct >= 70 ? .orange : Theme.accent }
    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.25), lineWidth: line)
            Circle().trim(from: 0, to: min(1, pct / 100))
                .stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if let p = pace {
                // Time marker: usage past it means running ahead of the clock.
                Capsule().fill(Color.primary.opacity(0.85))
                    .frame(width: max(1.5, line * 0.5), height: line + 4)
                    .offset(y: -size / 2)
                    .rotationEffect(.degrees(p * 360))
            }
        }
        .frame(width: size, height: size)
    }
}

struct UsageButton: View {
    @State private var reply: UsageReply?
    @State private var show = false

    // Outer ring: the overall limits (session or weekly, all models). Inner ring: a per-model weekly limit (e.g. Fable).
    private static func isOverall(_ l: UsageLimit) -> Bool { l.id == "seven_day" || l.id.hasPrefix("five_hour") }
    private var top: UsageLimit? { reply?.limits?.filter(Self.isOverall).max { $0.pct < $1.pct } ?? reply?.limits?.first }
    private var inner: UsageLimit? { reply?.limits?.filter { !Self.isOverall($0) }.max { $0.pct < $1.pct } }

    var body: some View {
        Button { show = true } label: {
            HStack(spacing: 5) {
                ZStack {
                    UsageRing(pct: top?.pct ?? 0, pace: top?.elapsed, size: 22, line: 3)
                    if let i = inner { UsageRing(pct: i.pct, size: 12, line: 2.5) }
                }
                if let t = top { Text("\(Int(t.pct.rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
        }
        .accessibilityLabel("Plan usage")
        .task {
            while !Task.isCancelled {
                if let r = try? await API.shared.usage() { reply = r }   // a dropped signal keeps the last figures
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
        .sheet(isPresented: $show) {
            UsageSheet(reply: reply) { reply = try? await API.shared.usage() }
                .presentationDetents([.medium])
        }
    }
}

struct UsageSheet: View {
    var reply: UsageReply?
    var refresh: () async -> Void

    var body: some View {
        NavigationStack {
            List {
                if let e = reply?.error ?? (reply?.stale == true ? reply?.note : nil) { Text(e).font(.footnote).foregroundStyle(.orange).listRowBackground(Theme.card) }
                ForEach(reply?.limits ?? []) { l in
                    HStack(spacing: 14) {
                        ZStack {
                            UsageRing(pct: l.pct, pace: l.elapsed, size: 44, line: 5)
                            Text("\(Int(l.pct.rounded()))%").font(.caption2.bold().monospacedDigit())
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(l.name).font(.body.weight(.medium))
                            if let d = l.resetDate {
                                Text("Resets \(Self.when(d))").font(.footnote).foregroundStyle(.secondary)
                            }
                            if let e = l.elapsed {
                                Text("\(Int(l.pct.rounded()))% used, \(Int((e * 100).rounded()))% of the \(l.id.hasPrefix("five_hour") ? "5 hours" : "week") gone")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            if let p = l.projected {
                                Text(p >= 100 ? "At this rate: runs out before reset (\(Int(p.rounded()))%)" : "At this rate: about \(Int(p.rounded()))% by reset")
                                    .font(.footnote.weight(.medium)).foregroundStyle(p >= 100 ? .red : p >= 85 ? .orange : .green)
                            }
                        }
                    }
                    .listRowBackground(Theme.card)
                }
                if reply == nil { ProgressView() }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("Plan usage")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { await refresh() }
        }
    }

    static func when(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_AU")
        f.timeZone = MsgTime.tz
        f.dateFormat = "EEE h:mm a"
        return f.string(from: d).replacingOccurrences(of: "AM", with: "am").replacingOccurrences(of: "PM", with: "pm")
    }
}
