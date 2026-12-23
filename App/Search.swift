import SwiftUI

// One session whose messages hold the words looked for (server 1.39+, /api/search). ts is the time of
// the newest such message, which is where a tap opens the session.
struct SearchHit: Codable, Hashable, Identifiable {
    var id: String
    var ts: String?
    var r: String?
    var count: Int?
    var text: String
    // Where the found words are in text, the one to open at, and each found word as it is written (server 1.39.1+).
    var marks: [[Int]]?
    var near: Int?
    var found: [String]?

    var target: Found { Found(words: found ?? [], near: (text as NSString).substring(from: min(near ?? 0, (text as NSString).length))) }
    var preview: AttributedString {
        var out = AttributedString(text)
        for m in marks ?? [] where m.count == 2 {
            if let r = Range(NSRange(location: m[0], length: m[1]), in: out) { Mark.paint(&out, r, strong: true) }
        }
        return out
    }
}

// totals: how many sessions match in each tab (active, scheduled, archived). left: chats the PC has
// still to read, on its first run or right after a lot of work.
struct SearchReply: Codable {
    var hits: [SearchHit]
    var totals: [Int]?
    var left: Int?
}

// What a search found in one message: the words as they are written there, and the text from the
// spot shown in the preview onwards, which is where the session opens.
struct Found: Equatable { var words: [String]; var near: String }

enum Mark {
    static func paint(_ s: inout AttributedString, _ r: Range<AttributedString.Index>, strong: Bool) {
        s[r].backgroundColor = strong ? .yellow : Color.yellow.opacity(0.35)
        s[r].foregroundColor = strong ? .black : .white
    }

    // Every place a found word stands as a whole word, in order.
    static func matches(_ text: String, _ words: [String]) -> [NSRange] {
        let t = text as NSString, letters = CharacterSet.alphanumerics
        func inWord(_ i: Int) -> Bool { i >= 0 && i < t.length && (Unicode.Scalar(t.character(at: i)).map(letters.contains) ?? false) }
        var out: [NSRange] = []
        for w in words {
            var from = 0
            while from < t.length {
                let r = t.range(of: w, options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: from, length: t.length - from))
                guard r.location != NSNotFound, r.length > 0 else { break }
                if !inWord(r.location - 1), !inWord(NSMaxRange(r)) { out.append(r) }
                from = NSMaxRange(r)
            }
        }
        return out.sorted { $0.location < $1.location }
    }

    // Letters and digits only, so the preview's plain text compares with a message full of formatting.
    private static func key(_ s: some StringProtocol) -> [Character] {
        var out: [Character] = []
        for c in s where c.isLetter || c.isNumber { out.append(contentsOf: c.lowercased()); if out.count >= 80 { break } }
        return out
    }

    // The match whose following text is most like the preview's: which piece it is in, and where.
    static func spot(_ texts: [String], _ f: Found) -> (piece: Int, range: NSRange)? {
        let near = key(f.near)
        var best: (piece: Int, range: NSRange)?, most = -1
        for (i, text) in texts.enumerated() {
            for r in matches(text, f.words) {
                guard let at = Range(r, in: text) else { continue }
                let same = zip(key(text[at.lowerBound...]), near).prefix { $0 == $1 }.count
                if same > most { most = same; best = (i, r) }
            }
        }
        return best
    }
}

private struct FoundKey: EnvironmentKey { static let defaultValue: Found? = nil }
extension EnvironmentValues {
    // Set on the one message a search opened.
    var found: Found? {
        get { self[FoundKey.self] }
        set { self[FoundKey.self] = newValue }
    }
}

// Text with the found words marked. spot: the match to open at; its line carries the id "found",
// which the list scrolls to. The line is found by laying out the text up to it, unseen, behind the text.
struct MarkedText: View {
    let text: AttributedString
    var spot: NSRange?
    var marker: Bool   // false inside a code block or table, which place their own
    @Environment(\.found) private var found

    init(_ text: AttributedString, spot: NSRange? = nil, marker: Bool = true) { self.text = text; self.spot = spot; self.marker = marker }
    init(_ text: String, spot: NSRange? = nil, marker: Bool = true) { self.init(AttributedString(text), spot: spot, marker: marker) }

    var body: some View {
        if let found {
            Text(marked(found)).background(alignment: .topLeading) {
                if marker, let spot, let r = Range(spot, in: text) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(AttributedString(text[..<r.upperBound])).fixedSize(horizontal: false, vertical: true)
                        Color.clear.frame(width: 1, height: 1).id("found")
                    }.hidden().accessibilityHidden(true)
                }
            }
        } else {
            Text(text)
        }
    }

    private func marked(_ f: Found) -> AttributedString {
        var out = text
        for r in Mark.matches(String(text.characters), f.words) {
            if let a = Range(r, in: text) { Mark.paint(&out, a, strong: r == spot) }
        }
        return out
    }
}

// Where the found word is inside a code block or table.
private struct SpotKey: PreferenceKey {
    static let defaultValue: CGPoint? = nil
    static func reduce(value: inout CGPoint?, nextValue: () -> CGPoint?) { value = value ?? nextValue() }
}

// Reports its own place as the found spot.
struct SpotMark: View {
    var body: some View {
        GeometryReader { g in Color.clear.preference(key: SpotKey.self, value: g.frame(in: .named("sideways")).origin) }
    }
}

// A code block or table, which scrolls sideways by itself. The message list can't see into it, so a
// marker behind it, level with the found spot, carries the id "found"; across is done in here.
struct SidewaysScroll<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var spot: CGPoint?

    var body: some View {
        ScrollViewReader { p in
            ScrollView(.horizontal, showsIndicators: false) {
                content
                    .coordinateSpace(.named("sideways"))
                    .onPreferenceChange(SpotKey.self) { spot = $0 }
                    .background(alignment: .topLeading) {
                        if let spot {
                            HStack(spacing: 0) {
                                Color.clear.frame(width: max(0, spot.x), height: 1)
                                Color.clear.frame(width: 1, height: 1).id("across")
                            }
                        }
                    }
            }
            .onChange(of: spot) { _, s in if s != nil { DispatchQueue.main.async { p.scrollTo("across", anchor: .center) } } }
        }
        .background(alignment: .topLeading) {
            if let spot {
                VStack(spacing: 0) {
                    Color.clear.frame(width: 1, height: max(0, spot.y))
                    Color.clear.frame(width: 1, height: 1).id("found")
                }
            }
        }
    }
}

struct SearchHitRow: View {
    let hit: SearchHit
    let session: Session

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(session.title).font(.subheadline.weight(.medium)).lineLimit(1)
                Spacer(minLength: 6)
                if let d = MsgTime.parse(hit.ts) { Text(MsgTime.listStamp(d)).font(.caption).foregroundStyle(.tertiary) }
            }
            (Text(hit.r == "user" ? "You: " : "Claude: ").foregroundStyle(.tertiary) + Text(hit.preview))
                .font(.footnote).foregroundStyle(.secondary).lineLimit(3)
            if let n = hit.count, n > 1 {
                Text("\(n) messages match, newest shown").font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
