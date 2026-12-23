import SwiftUI

// One row of the "/" menu: a skill the session knows, or a command of the desktop app (server /api/commands).
struct SlashCommand: Codable, Hashable, Identifiable {
    var name: String
    var about: String?
    var kind: String?
    var id: String { name }
    // "anthropic-skills:pdf" reads as "pdf", with where it comes from beside it.
    var short: String { name.split(separator: ":").last.map(String.init) ?? name }
    var source: String? {
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count > 1 else { return kind == "command" ? "Command" : nil }
        // A connector's skills carry its long id, which says nothing to a person.
        return UUID(uuidString: parts[0]) != nil ? "Connector" : parts[0].replacingOccurrences(of: "-", with: " ").capitalized
    }

    // What is being typed after the "/", or nil once it is no longer just a command name.
    static func query(_ text: String) -> String? {
        guard text.hasPrefix("/"), !text.contains(where: \.isWhitespace) else { return nil }
        return String(text.dropFirst()).lowercased()
    }

    static func matches(_ all: [SlashCommand], _ q: String) -> [SlashCommand] {
        guard !q.isEmpty else { return all }
        func rank(_ c: SlashCommand) -> Int? {
            let s = c.short.lowercased(), n = c.name.lowercased()
            if s == q || n == q { return 0 }
            if s.hasPrefix(q) || n.hasPrefix(q) { return 1 }
            if n.contains(q) { return 2 }
            return q.count > 2 && (c.about ?? "").lowercased().contains(q) ? 3 : nil
        }
        return all.enumerated().compactMap { i, c in rank(c).map { ($0, i, c) } }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }
}

// Shows above the reply box while its text is "/something". A tap fills the name in, ready for
// extra words or Send.
struct CommandMenu: View {
    @Binding var text: String
    let sessionID: String?
    @State private var all: [SlashCommand] = []
    @State private var state = Phase.loading
    private enum Phase { case loading, ready, failed }
    private static var cache: [String: [SlashCommand]] = [:]

    var body: some View {
        if let q = SlashCommand.query(text) {
            let rows = SlashCommand.matches(all, q)
            Group {
                if !rows.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(rows) { row($0) }
                        }
                    }
                    .frame(height: min(CGFloat(rows.count) * 54, 236))
                    .scrollDismissesKeyboard(.never)
                } else {
                    Text(note).font(.footnote).foregroundStyle(.secondary).padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .task(id: sessionID) { await load() }
        }
    }

    private var note: String {
        switch state {
        case .loading: return "Loading skills and commands…"
        case .failed: return "Could not load the list from your PC. You can still type the command and send it."
        case .ready: return "No match. It is sent as typed."
        }
    }

    private func row(_ c: SlashCommand) -> some View {
        Button { text = "/\(c.name) " } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("/" + c.short).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                    if let s = c.source { Text(s).font(.caption2).foregroundStyle(.secondary) }
                }
                Text(c.about ?? "").font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 54, maxHeight: 54, alignment: .leading)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("cmd-\(c.name)")
    }

    private func load() async {
        let key = sessionID ?? ""
        if let c = Self.cache[key] { all = c; state = .ready }
        do {
            let got = try await API.shared.commands(sessionID)
            Self.cache[key] = got
            all = got
            state = .ready
        } catch { if all.isEmpty && !Task.isCancelled { state = .failed } }
    }
}
