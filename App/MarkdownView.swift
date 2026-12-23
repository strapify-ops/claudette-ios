import SwiftUI

// Claude's replies: headings, lists, quotes, code blocks and tables, with inline Markdown
// (bold, italics, code, links) done by AttributedString.
// A table cell: as wide as its text, up to 220 points, then it wraps and the row grows with it. (A
// plain maximum width kept every row one line high and cut long cells off with "…".)
private struct CellWidth: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let v = subviews.first else { return .zero }
        let one = v.sizeThatFits(.unspecified)
        return one.width <= 220 ? one : v.sizeThatFits(ProposedViewSize(width: 220, height: nil))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let size = sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache)
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(size))
    }
}

struct MarkdownView: View {
    let text: String
    @Environment(\.found) private var found

    enum Part: Hashable {
        case para(String), heading(String, Int), bullet(String, String, Int), quote(String), code(String), table([[String]]), rule
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let parts = Self.parse(text)
            let spot = found.flatMap { Mark.spot(parts.map(Self.plain), $0) }
            ForEach(Array(parts.enumerated()), id: \.offset) { i, p in view(p, spot?.piece == i ? spot?.range : nil) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func view(_ p: Part, _ spot: NSRange?) -> some View {
        switch p {
        case .para(let s): MarkedText(Self.inline(s), spot: spot)
        case .heading(let s, let level):
            MarkedText(Self.inline(s), spot: spot).font(level <= 1 ? .title3.bold() : level == 2 ? .headline : .subheadline.bold())
        case .bullet(let mark, let s, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(mark).foregroundStyle(.secondary)
                MarkedText(Self.inline(s), spot: spot)
            }.padding(.leading, 4 + CGFloat(depth) * 18)
        case .quote(let s):
            MarkedText(Self.inline(s), spot: spot).foregroundStyle(.secondary).padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(.secondary).frame(width: 3) }
        case .code(let s):
            SidewaysScroll {
                MarkedText(s, spot: spot, marker: false)
                    .background(alignment: .topLeading) {
                        if let spot {
                            let (above, line) = Self.before(s, spot)
                            VStack(alignment: .leading, spacing: 0) {
                                if let above { Text(above) }
                                HStack(spacing: 0) { Text(line); SpotMark().frame(width: 1, height: 1) }
                            }.fixedSize().hidden().accessibilityHidden(true)
                        }
                    }
                    .font(.system(.footnote, design: .monospaced)).padding(10)
            }
            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
        case .table(let rows):
            // The found spot counts along the whole table's text; find the cell it is in.
            let at = spot.flatMap { Self.cell(rows, $0) }
            SidewaysScroll {
                Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 6) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { j, cell in
                                let here = at?.row == i && at?.column == j
                                CellWidth { MarkedText(Self.inline(cell), spot: here ? at?.range : nil, marker: false).font(i == 0 ? .footnote.bold() : .footnote) }
                                    .background { if here { SpotMark() } }
                            }
                        }
                        if i == 0 { Divider() }
                    }
                }.padding(10)
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
        case .rule: Divider()
        }
    }

    // A part's text as it reads on screen; a table's cells one after the other.
    private static func plain(_ p: Part) -> String {
        func flat(_ s: String) -> String { String(inline(s).characters) }
        switch p {
        case .para(let s), .heading(let s, _), .bullet(_, let s, _), .quote(let s): return flat(s)
        case .code(let s): return s
        case .table(let rows): return rows.flatMap { $0 }.map(flat).joined(separator: "\n")
        case .rule: return ""
        }
    }

    private static func cell(_ rows: [[String]], _ r: NSRange) -> (row: Int, column: Int, range: NSRange)? {
        var start = 0
        for (i, row) in rows.enumerated() {
            for (j, c) in row.enumerated() {
                let n = (String(inline(c).characters) as NSString).length
                if r.location < start + n { return (i, j, NSRange(location: r.location - start, length: r.length)) }
                start += n + 1
            }
        }
        return nil
    }

    // The lines above the found one, and the found line up to the found word.
    private static func before(_ s: String, _ r: NSRange) -> (above: String?, line: String) {
        var lines = (s as NSString).substring(to: r.location).components(separatedBy: "\n")
        let line = lines.removeLast()
        return (lines.isEmpty ? nil : lines.joined(separator: "\n"), line)
    }

    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    static func parse(_ text: String) -> [Part] {
        var out: [Part] = []
        var para: [String] = []
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")[...]
        var stack: [Int] = []  // indents of the open list levels
        func depth(_ raw: String) -> Int {
            let i = Self.indent(raw)
            while let last = stack.last, last > i { stack.removeLast() }
            if stack.last != i {
                if let last = stack.last, i - last < 2 { return stack.count - 1 }
                stack.append(i)
            }
            return min(stack.count - 1, 4)
        }
        func flush() { if !para.isEmpty { out.append(.para(para.joined(separator: "\n"))); para = [] } }

        while let raw = lines.first {
            lines = lines.dropFirst()
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                flush()
                var code: [String] = []
                while let l = lines.first {
                    lines = lines.dropFirst()
                    if l.trimmingCharacters(in: .whitespaces).hasPrefix("```") { break }
                    code.append(l)
                }
                out.append(.code(code.joined(separator: "\n")))
            } else if line.isEmpty {
                flush()
            } else if line.hasPrefix("|") {
                flush(); stack = []
                var rows: [[String]] = [cells(line)]
                while let l = lines.first, l.trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    lines = lines.dropFirst()
                    let c = cells(l)
                    if c.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { continue }
                    rows.append(c)
                }
                out.append(.table(rows))
            } else if let h = line.firstIndex(where: { $0 != "#" }), line.hasPrefix("#"), line[h] == " " {
                flush(); stack = []
                out.append(.heading(String(line[h...]).trimmingCharacters(in: .whitespaces), line.distance(from: line.startIndex, to: h)))
            } else if line == "---" || line == "***" {
                flush(); out.append(.rule)
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                flush()
                let depth = depth(raw)
                out.append(.bullet(depth.isMultiple(of: 2) ? "•" : "◦", String(line.dropFirst(2)), depth))
            } else if let dot = line.firstIndex(of: "."), line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty,
                      line.index(after: dot) < line.endIndex, line[line.index(after: dot)] == " " {
                flush()
                out.append(.bullet(String(line[...dot]), String(line[line.index(dot, offsetBy: 2)...]), depth(raw)))
            } else if line.hasPrefix(">") {
                flush()
                out.append(.quote(String(line.dropFirst()).trimmingCharacters(in: .whitespaces)))
            } else {
                if Self.indent(raw) == 0 { stack = [] }
                para.append(raw)
            }
        }
        flush()
        return out
    }

    // Leading whitespace in columns (tab = 4).
    private static func indent(_ raw: String) -> Int {
        raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    }

    private static func cells(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
