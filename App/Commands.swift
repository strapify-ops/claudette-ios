import SwiftUI

// One row of the "/" menu: a skill the session knows, or a command of the desktop app (server /api/commands).
struct SlashCommand: Codable, Hashable, Identifiable {
    var name: String
    var about: String?
    var kind: String?
    var first: Bool?      // starts only as the first thing in a message (server 1.50+)
    var id: String { name }
    var onlyFirst: Bool { kind == "command" || first == true }
    // "anthropic-skills:pdf" reads as "pdf", with where it comes from beside it.
    var short: String { name.split(separator: ":").last.map(String.init) ?? name }
    var source: String? {
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count > 1 else { return kind == "command" ? "Command" : nil }
        // A connector's skills carry its long id, which says nothing to a person.
        return UUID(uuidString: parts[0]) != nil ? "Connector" : parts[0].replacingOccurrences(of: "-", with: " ").capitalized
    }

    // The "/name" being typed where the cursor stands, anywhere in the message: at its start, or after a space or a new
    // line. Nil in "and/or", a web address or a path, and once the name is finished.
    struct Typed: Equatable {
        let range: NSRange      // from the "/" to the cursor, counted like UITextView does
        let q: String
        let rest: String        // what of the word stands behind the cursor
        let isFirst: Bool
        // What a picked name takes the place of: the rest of the word only when it is the rest of that name.
        func taken(by c: SlashCommand) -> NSRange {
            let all = q + rest.lowercased()
            guard !rest.isEmpty, c.name.lowercased().hasPrefix(all) || c.short.lowercased().hasPrefix(all) else { return range }
            return NSRange(location: range.location, length: range.length + (rest as NSString).length)
        }
    }
    static func typed(_ text: String, at cursor: Int) -> Typed? {
        let s = text as NSString
        guard cursor > 0, cursor <= s.length else { return nil }
        let space = s.rangeOfCharacter(from: .whitespacesAndNewlines, options: .backwards, range: NSRange(location: 0, length: cursor))
        let from = space.location == NSNotFound ? 0 : NSMaxRange(space)
        let range = NSRange(location: from, length: cursor - from), word = s.substring(with: range)
        guard word.hasPrefix("/"), word.dropFirst().allSatisfy({ $0.isLetter || $0.isNumber || "-_:.".contains($0) }) else { return nil }
        let end = s.rangeOfCharacter(from: .whitespacesAndNewlines, range: NSRange(location: cursor, length: s.length - cursor)).location
        let rest = s.substring(with: NSRange(location: cursor, length: (end == NSNotFound ? s.length : end) - cursor))
        return Typed(range: range, q: word.dropFirst().lowercased(), rest: rest, isFirst: s.substring(to: from).allSatisfy(\.isWhitespace))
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

// Shows above the reply box while a "/something" is being typed in it. A tap fills the name in where the cursor
// stands, ready for more words or Send.
struct CommandMenu: View {
    let typed: SlashCommand.Typed?
    let box: BoxHandle
    let sessionID: String?
    var tallest: CGFloat = 236
    var resized: () -> Void = {}
    @State private var all: [SlashCommand] = []
    @State private var state = Phase.loading
    private enum Phase { case loading, ready, failed }
    private static var cache: [String: [SlashCommand]] = [:]

    var body: some View {
        // In the middle of a message a skill works, a command of the desktop app doesn't, and a "/" that is no command
        // (a path, 24/7) is nothing to speak about.
        if let t = typed, case let rows = SlashCommand.matches(t.isFirst ? all : all.filter { !$0.onlyFirst }, t.q), t.isFirst || state != .ready || !rows.isEmpty {
            Group {
                if !rows.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(rows) { row($0, t.taken(by: $0)) }
                        }
                    }
                    .frame(height: min(CGFloat(rows.count) * 54, tallest))
                    .scrollDismissesKeyboard(.never)
                } else {
                    Text(note).font(.footnote).foregroundStyle(.secondary).padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .task(id: sessionID) { await load() }
            .onAppear(perform: resized)
            .onChange(of: rows.count) { resized() }
        }
    }

    private var note: String {
        switch state {
        case .loading: return "Loading skills and commands…"
        case .failed: return "Could not load the list from your PC. You can still type the command and send it."
        case .ready: return "No match. It is sent as typed."
        }
    }

    private func row(_ c: SlashCommand, _ range: NSRange) -> some View {
        Button { box.put("/" + c.name, over: range) } label: {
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
