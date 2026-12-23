import SwiftUI

// Picks live outside the view, keyed by the question's id: the list re-keys its rows as new
// messages arrive (the window slides), which used to wipe a tapped option before Submit (15 Dec).
final class AskPicks: ObservableObject {
    static let shared = AskPicks()
    @Published var picked: [String: [Int: Set<String>]] = [:]
    @Published var other: [String: [Int: String]] = [:]
    @Published var page: [String: Int] = [:]
    @Published var sent: Set<String> = []
}

// The desktop's question card (AskUserQuestion). Answerable from the phone until it has a result.
struct AskCard: View {
    let m: Message
    let sessionID: String
    @ObservedObject private var store = AskPicks.shared
    @State private var sending = false
    @State private var error: String?
    @Environment(\.found) private var found

    private var key: String { m.id ?? "\(sessionID)|\(m.ts ?? "")" }
    private var picked: [Int: Set<String>] {
        get { store.picked[key] ?? [:] }
        nonmutating set { store.picked[key] = newValue }
    }
    private var other: [Int: String] {
        get { store.other[key] ?? [:] }
        nonmutating set { store.other[key] = newValue }
    }
    private var page: Int {
        get { store.page[key] ?? 0 }
        nonmutating set { store.page[key] = newValue }
    }
    private var sent: Bool {
        get { store.sent.contains(key) }
        nonmutating set { if newValue { store.sent.insert(key) } else { store.sent.remove(key) } }
    }

    private var qs: [AskQuestion] { m.questions ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let a = m.answered {
                Label("Answered", systemImage: "checkmark.circle").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                let spot = found.flatMap { Mark.spot(qs.map(\.question), $0) }
                ForEach(Array(qs.enumerated()), id: \.offset) { i, q in
                    MarkedText(q.question, spot: spot?.piece == i ? spot?.range : nil).font(.footnote).foregroundStyle(.secondary)
                }
                Text(a).font(.footnote)
            } else if sent {
                HStack(spacing: 8) { ProgressView(); Text("Answering on your PC…") }.font(.footnote).foregroundStyle(.secondary)
            } else if !qs.isEmpty {
                question(qs[min(page, qs.count - 1)])
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.userBubble.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(m.answered == nil && !sent ? Color.yellow : Color.clear, lineWidth: 2))
    }

    @ViewBuilder private func question(_ q: AskQuestion) -> some View {
        let multi = q.multiSelect == true
        HStack {
            Label("Claude needs your answer", systemImage: "exclamationmark.bubble.fill").font(.subheadline.weight(.bold)).foregroundStyle(.yellow)
            Spacer()
            if qs.count > 1 { Text("\(page + 1) of \(qs.count)").font(.caption).foregroundStyle(.secondary) }
        }
        MarkedText(q.question, spot: found.flatMap { Mark.spot([q.question], $0)?.range }).font(.subheadline.weight(.medium))
        if multi { Text("Pick any").font(.caption).foregroundStyle(.secondary) }
        ForEach(q.options, id: \.label) { o in
            let on = picked[page, default: []].contains(o.label)
            Button { toggle(o.label, multi: multi) } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: multi ? (on ? "checkmark.square.fill" : "square") : (on ? "largecircle.fill.circle" : "circle"))
                        .foregroundStyle(on ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(o.label).foregroundStyle(.primary)
                        if let d = o.description, !d.isEmpty { Text(d).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(on ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.3)))
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        TextField("Other (type your own answer)", text: Binding(get: { other[page] ?? "" }, set: { other[page] = $0 }), axis: .vertical)
            .textFieldStyle(.roundedBorder).font(.subheadline)
        if let error { Text(error).font(.caption).foregroundStyle(.orange) }
        HStack {
            if page > 0 { Button("Back") { page -= 1 }.buttonStyle(.bordered) }
            Spacer()
            if page < qs.count - 1 {
                Button("Next") { page += 1 }.buttonStyle(.borderedProminent).disabled(!ready(page))
            } else {
                Button(sending ? "Sending…" : "Submit") { submit() }.buttonStyle(.borderedProminent)
                    .disabled(sending || !(0..<qs.count).allSatisfy(ready))
            }
        }
    }

    private func ready(_ i: Int) -> Bool {
        !(picked[i] ?? []).isEmpty || !(other[i] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func toggle(_ label: String, multi: Bool) {
        var s = picked[page, default: []]
        if multi { if s.contains(label) { s.remove(label) } else { s.insert(label) } }
        else { s = s.contains(label) ? [] : [label] }
        picked[page] = s
    }

    private func submit() {
        guard let askID = m.id else { return }
        // In the card's own option order, the order the desktop shows them.
        let answers: [[String: Any]] = qs.enumerated().map { i, q in
            ["labels": q.options.map(\.label).filter { picked[i, default: []].contains($0) }, "other": other[i] ?? ""]
        }
        sending = true; error = nil
        Task {
            do {
                let r = try await API.shared.answer(sessionID, askID: askID, answers: answers)
                if r.ok == true { sent = true } else { error = r.error ?? "Could not answer" }
            } catch { self.error = error.localizedDescription }
            sending = false
        }
    }
}

// The desktop's next-step box: recap, one question and buttons. Reply buttons send their text.
struct WrapCard: View {
    let m: Message
    let sessionID: String
    @EnvironmentObject var store: Store
    @State private var tapped = false
    @Environment(\.found) private var found

    var body: some View {
        let spot = found.flatMap { Mark.spot([m.recap ?? "", m.ask ?? ""], $0) }
        VStack(alignment: .leading, spacing: 8) {
            if let r = m.recap, !r.isEmpty { MarkedText(r, spot: spot?.piece == 0 ? spot?.range : nil).font(.footnote).foregroundStyle(.secondary) }
            if let a = m.ask, !a.isEmpty {
                MarkedText(a, spot: spot?.piece == 1 ? spot?.range : nil).font(.subheadline.weight(.medium))
                if m.done != true && !tapped, let acts = m.actions, !acts.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(Array(acts.enumerated()), id: \.offset) { n, x in
                            if let app = x.action {
                                // Commit, PR and the like run in the desktop app itself.
                                Text("\(appLabel(app, x.label)) (on PC)").font(.footnote)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(Color.secondary.opacity(0.15), in: Capsule()).foregroundStyle(.secondary)
                            } else if n == 0 {
                                Button(x.label) { reply(x.label) }.buttonStyle(.borderedProminent)
                            } else {
                                Button(x.label) { reply(x.label) }.buttonStyle(.bordered)
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.3)))
    }

    private func appLabel(_ app: String, _ fallback: String) -> String {
        ["commit": "Commit", "create_pr": "Create PR", "merge": "Merge", "verify": "Verify", "archive": "Archive", "new_session": "New session"][app] ?? fallback
    }
    private func reply(_ text: String) { tapped = true; store.send(to: sessionID, text: text, files: []) }
}
