import SwiftUI

// One session whose messages hold the words looked for (server 1.39+, /api/search). ts is the time of
// the newest such message, which is where a tap opens the session.
struct SearchHit: Codable, Hashable, Identifiable {
    var id: String
    var ts: String?
    var r: String?
    var count: Int?
    var text: String
}

// totals: how many sessions match in each tab (active, scheduled, archived). left: chats the PC has
// still to read, on its first run or right after a lot of work.
struct SearchReply: Codable {
    var hits: [SearchHit]
    var totals: [Int]?
    var left: Int?
}

// Shows the words that were searched for.
enum Mark {
    static func words(_ q: String) -> [String] {
        q.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: CharacterSet.alphanumerics.inverted) }.filter { !$0.isEmpty }
    }

    // Like the PC's index: a word counts where it starts, in capitals or not.
    static func mark(_ s: AttributedString, _ words: [String]) -> AttributedString {
        guard !words.isEmpty else { return s }
        var out = s
        for w in words {
            var from = s.startIndex
            while from < s.endIndex, let hit = s[from...].range(of: w, options: [.caseInsensitive, .diacriticInsensitive]) {
                let starts = hit.lowerBound == s.startIndex || {
                    let c = s.characters[s.characters.index(before: hit.lowerBound)]
                    return !(c.isLetter || c.isNumber)
                }()
                if starts {
                    out[hit].backgroundColor = Color.yellow.opacity(0.35)
                    out[hit].foregroundColor = .white
                }
                from = hit.upperBound
            }
        }
        return out
    }
}

private struct MarkedWordsKey: EnvironmentKey { static let defaultValue: [String] = [] }
extension EnvironmentValues {
    // The words to show marked in a message opened from a search.
    var markedWords: [String] {
        get { self[MarkedWordsKey.self] }
        set { self[MarkedWordsKey.self] = newValue }
    }
}

struct SearchHitRow: View {
    let hit: SearchHit
    let session: Session
    let words: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(session.title).font(.subheadline.weight(.medium)).lineLimit(1)
                Spacer(minLength: 6)
                if let d = MsgTime.parse(hit.ts) { Text(MsgTime.listStamp(d)).font(.caption).foregroundStyle(.tertiary) }
            }
            (Text(hit.r == "user" ? "You: " : "Claude: ").foregroundStyle(.tertiary) + Text(Mark.mark(AttributedString(hit.text), words)))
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
