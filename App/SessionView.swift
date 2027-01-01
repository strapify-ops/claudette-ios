import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// One block in the transcript: a reply, a user message, or a folded run of tool steps.
enum Block: Identifiable {
    case user(Int, Message)
    case asst(Int, Message)
    case steps(Int, [Message], live: Bool)
    case card(Int, Message)   // the desktop's question card or next-step box

    var date: Date? {
        switch self {
        case .user(_, let m), .asst(_, let m), .card(_, let m): return MsgTime.parse(m.ts)
        case .steps(_, let run, _): return MsgTime.parse(run.first?.ts)
        }
    }

    // Row identity: a question card keeps its own id, so a sliding message window doesn't rebuild it.
    var key: String {
        if case .card(let i, let m) = self { return m.id.map { "c" + $0 } ?? "i\(i)" }
        return "i\(id)"
    }
    var id: Int {
        switch self { case .user(let i, _), .asst(let i, _), .steps(let i, _, _), .card(let i, _): return i }
    }
}

// Rows are numbered by the message, not by its place in the list: the PC sends the last 300, so every
// new message moves all the places along, and each row would redraw as its neighbour.
func blocks(_ msgs: [Message], working: Bool) -> [Block] {
    var out: [Block] = []
    var i = 0
    while i < msgs.count {
        let m = msgs[i], n = m.n ?? i
        if m.r == "user" { out.append(.user(n, m)); i += 1; continue }
        if m.r == "asst" || m.r == "file" { out.append(.asst(n, m)); i += 1; continue } // files Claude sent show inline, like a reply
        if m.r == "ask" || m.r == "wrap" { out.append(.card(n, m)); i += 1; continue }
        var run: [Message] = []
        let own: Set<String> = ["user", "asst", "file", "ask", "wrap"]
        while i < msgs.count, !own.contains(msgs[i].r) { run.append(msgs[i]); i += 1 }
        out.append(.steps(n, run, live: working && i == msgs.count))
    }
    return out
}

struct SessionView: View {
    // The session's id, or "new:<id>" for one the PC is still starting: the screen stays the same one
    // when the real id comes in, with whatever is being typed.
    let route: String
    private var id: String { store.started[route] ?? route }
    private var starting: Bool { id.hasPrefix(OutJob.newRoute) }
    @EnvironmentObject var store: Store
    @State private var detail: Detail?
    @State private var kept: Detail?       // as saved on the phone, until the PC has answered
    @State private var error: String?
    @State private var text = ""
    @State private var files: [Attachment] = []
    @State private var suggestion = ""
    @State private var suggestKey = ""
    @State private var lastSig = ""
    @FocusState private var focused: Bool
    @State private var viewing: ViewedAttachment?   // the picture open full screen, if any
    @State private var reading: URL?   // the PDF or other file open, if any
    @State private var watch = LoadWatch()   // how the messages are coming along
    @State private var linked: LinkedFile?   // the file link just tapped, until it opens
    @Environment(\.scenePhase) private var scenePhase
    // Bumped when the app comes back to the front: rebuilding the list fixes iOS leaving it
    // pushed up with an empty grey area until the owner scrolled (29 Nov).
    @State private var listID = 0
    // At the end the list keeps up with new messages; once the reader scrolls up it holds still.
    @State private var atEnd = true
    @State private var hand = ScrollHand()
    // Opened from a search: the message found, held in view until the reader goes back to the latest.
    @State private var jump: Store.Jump?
    @State private var placing = false     // the list stays unseen until it is at the found words
    @State private var foundAt: Int?       // its number in the session
    @State private var asking: String?     // its time, while the PC is asked for the part around it

    private var session: Session? { detail?.session ?? store.session(id) }

    private func open(link url: URL) {
        let mine = LinkedFile(name: url.path.isEmpty ? url.absoluteString : (url.path as NSString).lastPathComponent)
        linked = mine
        Task {
            // Closed, or another link tapped meanwhile: this one no longer opens by itself.
            do {
                let f = try await API.shared.linkedFile(session: id, link: url.absoluteString)
                guard linked?.id == mine.id else { return }
                linked?.name = f.name
                linked?.key = f.k
                let file = try await FileFetch.shared.get(f, session: id)
                guard linked?.id == mine.id else { return }
                linked = nil
                reading = file
            } catch { if linked?.id == mine.id { linked?.error = error.localizedDescription } }
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {   // not Lazy: lazy rows guessed their heights and the bottom jump landed on blank space
                    if let d = detail {
                        if let n = d.newer, n > 0 {
                            Text("An earlier part of this chat").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                        } else if d.total > d.messages.count {
                            Text("Showing the last \(d.messages.count) of \(d.total)").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                        }
                        let bs = blocks(d.messages, working: d.session.isWorking)
                        ForEach(Array(bs.enumerated()), id: \.element.key) { n, b in
                            if let day = MsgTime.dayChange(b.date, n > 0 ? bs[n - 1].date : nil) {
                                Text(day).font(.caption2.weight(.medium)).foregroundStyle(.tertiary)
                                    .frame(maxWidth: .infinity).padding(.vertical, 4)
                            }
                            let hit = foundAt == b.id
                            BlockView(block: b, sessionID: id)
                                .environment(\.found, hit ? jump?.found : nil)
                                .background { if hit { RoundedRectangle(cornerRadius: 10).fill(Theme.accent.opacity(0.13)).padding(-6) } }
                        }
                        if let n = d.newer, n > 0 {
                            Button("\(n) newer message\(n == 1 ? "" : "s"). Go to the latest") { latest(proxy) }
                                .font(.footnote.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 10)
                        } else {
                        // A message the desktop is holding shows once, as a "Queued" bubble, not also as "Sent".
                        let queuedTexts = Set((d.queue ?? []).compactMap { $0.text }.map(normalise))
                        // ...and a sent message already in the transcript shows once too (checked here, not only on the next poll).
                        let shownUser = d.messages.suffix(60).filter { $0.r == "user" }.map { normalise($0.t ?? "") }
                        ForEach((store.outgoing[id] ?? []).filter { o in
                            let mine = normalise(o.text), full = normalise(cleanAttachmentLines(o.sentText ?? o.text, hasImages: true))
                            return !(o.state == .sent && shownUser.contains { $0 == mine || $0 == full || (!mine.isEmpty && $0.hasPrefix(mine)) })
                        }.filter { o in
                            !(o.state == .sent && (queuedTexts.contains(normalise(cleanAttachmentLines(o.sentText ?? o.text, hasImages: true))) || queuedTexts.contains(normalise(o.text))))
                        }) { o in OutgoingView(o: o, sessionID: id) }
                        ForEach(Array((d.queue ?? []).enumerated()), id: \.offset) { _, q in
                            QueuedBubble(item: q, sessionID: id)
                        }
                        if let p = d.session.pending {
                            PendingNote(action: p, error: d.session.pendingError)
                        }
                        if d.session.isWorking {
                            HStack(spacing: 8) {
                                ProgressView(); Text("Claude is working…").foregroundStyle(.secondary)
                                Spacer()
                                StopButton(sessionID: id)
                            }.font(.footnote)
                        } else if let why = d.session.stopped {
                            StoppedCard(why: why, sent: (store.outgoing[id] ?? []).contains { $0.state != .failed }) {
                                if store.send(to: id, text: "Continue where you stopped.", files: []) { latest(proxy) }
                            }
                        } else if let n = d.session.needsAction, !n.isEmpty {
                            NeedsYouCard(text: n)
                        }
                        }
                    } else {
                        ForEach(store.outgoing[id] ?? []) { o in OutgoingView(o: o, sessionID: id) }
                    }
                    if detail != nil || starting {
                    } else if let error {
                        Text(error).foregroundStyle(.orange)
                    } else {
                        LoadingNote(watch: watch, title: "Opening this session").padding(.vertical, 24)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 12).padding(.top, 8)
                .background(EndWatcher(atEnd: $atEnd, hand: hand) { toEnd(proxy) })
                .id(listID)
                .opacity(placing && detail != nil ? 0 : 1)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .watchHand(hand)
            .background(Theme.bg)
            .overlay(alignment: .bottomTrailing) {
                ZStack {
                    if !atEnd || (detail?.newer ?? 0) > 0 {
                        Button { latest(proxy) } label: {
                            Image(systemName: "arrow.down").font(.system(size: 16, weight: .semibold)).frame(width: 40, height: 40)
                                .background(Theme.userBubble, in: Circle()).overlay(Circle().stroke(.white.opacity(0.15)))
                        }
                        .accessibilityLabel("Go to the latest message")
                        .padding(.trailing, 14).padding(.bottom, 10)
                        .transition(.opacity)
                    }
                }.animation(.easeOut(duration: 0.15), value: atEnd)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    if let l = store.pcLogin, l.out { SignInCard(l: l, slim: true).padding(.horizontal, 12).padding(.vertical, 5).background(Theme.userBubble) }
                    Composer(sessionID: id, text: $text, files: $files, suggestion: suggestion) {
                        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !t.isEmpty || !files.isEmpty else { return }
                        guard store.send(to: id, text: t, files: files) else { return }
                        text = ""
                        files = []
                        suggestion = ""
                        latest(proxy)
                    }
                }
            }
            .onChange(of: lastSig) { old, _ in
                if old.isEmpty, let at = foundAt, let b = blocks(detail?.messages ?? [], working: false).first(where: { $0.id == at }) {
                    show(b.key, proxy)
                } else if old.isEmpty { placed(); proxy.scrollTo("end", anchor: .bottom) } else if atEnd { toEnd(proxy) }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { watch.woke() }
                guard phase == .active, atEnd else { return }   // reading further up: come back to the same place
                listID += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
        .environment(\.openImage, { viewing = ViewedAttachment(id: UUID(), image: $0) })
        .environment(\.openFile, { reading = $0 })
        // A link in a reply to a file on the PC, which iOS can't open by itself.
        .environment(\.openURL, OpenURLAction { url in
            if OnPC.wants(url) { OnPC.shared.open(url); return .handled }
            guard LinkedFile.isFile(url) else { return store.follow(url) ? .handled : .systemAction }
            open(link: url)
            return .handled
        })
        .overlay(alignment: .top) {
            VStack(spacing: 0) {
                if let linked { LinkedFileNote(link: linked, sessionID: id) { self.linked = nil } }
                OnPCNote()
                if detail != nil { StaleNote(watch: watch, kept: kept != nil).padding(.top, 6) }
            }
        }
        .fullScreenCover(isPresented: Binding(get: { reading != nil }, set: { if !$0 { reading = nil } })) {
            if let reading { FileViewer(url: reading) { self.reading = nil } }
        }
        .fullScreenCover(item: $viewing) { v in
            ZoomImage(image: v.image) { viewing = nil }
        }
        .navigationTitle(session?.title ?? (starting ? "New session" : "Session"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if let s = session {
                        Text([s.model, s.effort].compactMap { $0 }.joined(separator: " · "))
                        if let p = s.pending, s.pendingError != nil {
                            Button("Try \(p == "archive" ? "archiving" : "restoring") again") { Task { await store.archive(id, "cancel"); act(p) } }
                            Button("Dismiss the error") { act("cancel") }
                        } else if let p = s.pending {
                            Button("Cancel \(p == "archive" ? "archiving" : "restoring")") { act("cancel") }
                        } else {
                            Button(s.archived ? "Restore" : "Archive") { act(s.archived ? "unarchive" : "archive") }
                        }
                        let cur = store.catalog.first { $0.id == s.model || (s.model ?? "").hasPrefix($0.id ?? "~") }
                        Section("Model") {
                            ForEach(store.catalog.filter(\.isMain)) { m in modelButton(m, cur) }
                            Menu("More models") {
                                ForEach(store.catalog.filter { !$0.isMain }) { m in modelButton(m, cur) }
                            }
                        }
                        if let efforts = cur?.efforts, !efforts.isEmpty {
                            Section("Effort") {
                                ForEach(efforts, id: \.id) { e in
                                    Button { store.send(to: id, text: "/effort \(e.id)", files: []) } label: {
                                        if s.effort == e.id { Label(e.name, systemImage: "checkmark") } else { Text(e.badge.map { "\(e.name)  (\($0))" } ?? e.name) }
                                    }
                                }
                            }
                        }
                        if cur?.fast == true {
                            Button { store.send(to: id, text: "/fast", files: []) } label: { Label("Fast mode (toggle)", systemImage: "hare") }
                        }
                    }
                } label: { Image(systemName: "ellipsis.circle") }.disabled(session == nil)
            }
        }
        .onAppear { (text, files) = Drafts.load(id) }
        .onChange(of: id) { old, now in Drafts.save(now, text: text, files: files); Drafts.clear(old) }
        .onChange(of: text) { _, t in Drafts.save(id, text: t, files: files) }
        .onChange(of: files.map(\.id)) { _, _ in Drafts.save(id, text: text, files: files) }
        .task(id: id) {
            if let j = store.jumps.removeValue(forKey: id) { jump = j; asking = j.ts; hand.jumping = true; placing = true }
            guard !starting else { return }
            // At once what it looked like last time; then what is new.
            if asking == nil, detail == nil, !Demo.on, let d = DetailStore.load(id) {
                kept = d
                var old = d
                old.session.working = nil; old.session.pending = nil; old.queue = nil   // true then, not now
                detail = old
                lastSig = "kept"
            }
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(detail == nil && self.error == nil ? 1 : detail?.session.isWorking == true ? 2 : 3))
            }
        }
    }

    private func toEnd(_ proxy: ScrollViewProxy) {
        atEnd = true
        withAnimation { proxy.scrollTo("end", anchor: .bottom) }
    }

    // Puts the found words a third of the way down the screen; the message's top when the words have
    // no place of their own (a file's name). Twice: the first pass can land before every row has its
    // height. Until then the list is not shown and nothing else may move it.
    private func show(_ key: String, _ proxy: ScrollViewProxy) {
        func go() {
            proxy.scrollTo(key, anchor: UnitPoint(x: 0.5, y: 0.12))
            proxy.scrollTo("found", anchor: UnitPoint(x: 0.5, y: 0.33))
        }
        atEnd = false
        DispatchQueue.main.async(execute: go)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: go)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { placing = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { placed() }
    }

    private func placed() {
        hand.jumping = false; placing = false
        if hand.left < 60 { atEnd = true }   // the found message is among the last ones
    }

    // Back to the end. From an earlier part of the session the newest messages are fetched first.
    private func latest(_ proxy: ScrollViewProxy) {
        guard (detail?.newer ?? 0) > 0 else { toEnd(proxy); return }
        asking = nil
        atEnd = true
        Task { await load(); toEnd(proxy) }
    }

    @ViewBuilder private func modelButton(_ m: CatalogModel, _ cur: CatalogModel?) -> some View {
        Button { if let mid = m.id { store.send(to: id, text: "/model \(mid)", files: []) } } label: {
            if m.key == cur?.key { Label(m.name, systemImage: "checkmark") } else { Text(m.name) }
        }
    }

    private func act(_ action: String) {
        Task { await store.archive(id, action); await load() }
    }

    private func load() async {
        guard !starting else { return }
        do {
            // Reading the end of the session again: from here on it is an ordinary open session.
            if atEnd, !hand.jumping, detail?.newer == 0 { asking = nil }
            let asked = asking
            let have = asked == nil ? (kept ?? detail)?.tag ?? "" : ""
            let new = try await watch.run { try await API.shared.detail(id, at: asked, have: have) }
            guard asked == asking else { return }   // went back to the latest while this was on its way
            guard var d = new ?? kept else { error = nil; return }     // nothing new
            kept = nil
            if new != nil { DetailStore.save(d) }
            // While reading further up, messages that drop out of the PC's last 300 stay on screen:
            // taking them off the top would move the text being read.
            if !atEnd, let old = detail?.messages, let first = d.messages.first?.n {
                if let i = old.firstIndex(where: { $0.n == first }) {
                    let now = Set(d.messages.map(\.n))   // a card that moved down is not shown twice
                    d.messages.insert(contentsOf: old[..<i].filter { !now.contains($0.n) }, at: 0)
                } else { atEnd = true }   // away so long that what was being read is gone: start from the end
            }
            if let at = d.at { foundAt = at }
            detail = d
            error = nil
            store.reconcile(id, with: d.messages)
            let sig = "\(d.total)|\(d.messages.last?.ts ?? "")|\(d.session.isWorking)|\(store.outgoing[id]?.count ?? 0)"
            if sig != lastSig { lastSig = sig }
            await loadSuggestion(d)
        } catch {
            if (error as? URLError)?.code == .cancelled || error is CancellationError { return }
            if case APIError.server("not found") = error { self.error = "This session is no longer on your PC."; if kept != nil { store.say(self.error!); kept = nil }; return }
            self.error = error is URLError ? nil : error.localizedDescription   // a bad signal: the loading note says so
        }
    }

    private func loadSuggestion(_ d: Detail) async {
        guard !d.session.isWorking, (d.newer ?? 0) == 0, d.messages.last(where: { $0.r == "user" || $0.r == "asst" })?.r == "asst" else {
            suggestion = ""; return
        }
        let key = "\(d.total)|\(d.messages.last?.ts ?? "")"
        guard key != suggestKey else { return }
        suggestKey = key
        suggestion = (try? await API.shared.suggest(id)) ?? ""
    }
}

struct BlockView: View {
    let block: Block
    let sessionID: String
    @State private var open = false
    @Environment(\.found) private var found

    var body: some View {
        switch block {
        case .user(_, let m):
            VStack(alignment: .trailing, spacing: 6) {
                ImageStrip(keys: m.imgs ?? [], pics: m.pics, sessionID: sessionID)
                if let t = Optional(cleanAttachmentLines(m.t ?? "", hasImages: !(m.imgs ?? []).isEmpty)), !t.isEmpty {
                    MarkedText(t, spot: found.flatMap { Mark.spot([t], $0)?.range })
                        .padding(10).background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 14))
                        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 14))
                        .messageMenu(key: "u\(m.ts ?? "")\(t.count)", text: t)
                }
                TimeLabel(ts: m.ts)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 40)
        case .asst(_, let m):
            VStack(alignment: .leading, spacing: 4) {
                if m.r == "file" {
                    if let c = m.t, !c.isEmpty { MarkedText(c, spot: found.flatMap { Mark.spot([c], $0)?.range }).font(.subheadline).foregroundStyle(.secondary) }
                    SentFiles(files: m.files ?? [], sessionID: sessionID)
                } else {
                    MarkdownView(text: m.t ?? "")
                        .messageMenu(key: "a\(m.ts ?? "")\((m.t ?? "").count)", text: m.t ?? "")
                }
                TimeLabel(ts: m.ts)
            }
        case .card(_, let m):
            if m.r == "ask" { AskCard(m: m, sessionID: sessionID) } else { WrapCard(m: m, sessionID: sessionID) }
        case .steps(_, let run, let live):
            let tools = run.filter { $0.r == "tool" }
            let errs = run.filter { $0.r == "err" }.count
            // An error Claude is still working on, or followed by more steps, is part of the work: grey, not red.
            // Red only when the steps ended on that error.
            let lastErr = run.lastIndex { $0.r == "err" }
            let stuck = !live && lastErr != nil && !run[(lastErr! + 1)...].contains { $0.r == "tool" }
            let shots = run.filter { $0.r == "shot" }
            VStack(alignment: .leading, spacing: 6) {
                if !tools.isEmpty || errs > 0 {
                    DisclosureGroup(isExpanded: $open) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(run.enumerated()), id: \.offset) { i, x in
                                if x.r == "tool" {
                                    (Text(x.short ?? x.name ?? "tool").bold() + Text((x.detail ?? "").isEmpty ? "" : " · \(x.detail!)"))
                                        .font(.caption).foregroundStyle(.secondary)
                                } else if x.r == "err" {
                                    Text(x.t ?? "").font(.caption.monospaced()).foregroundStyle(stuck && i == lastErr ? Color.red : Color.secondary)
                                }
                            }
                        }.padding(.top, 4)
                    } label: {
                        HStack(spacing: 4) {
                            Text(live ? "Working · \(tools.last?.short ?? tools.last?.name ?? "")" : "\(tools.count) step\(tools.count == 1 ? "" : "s")")
                            if errs > 0 { Text("· \(errs) error\(errs == 1 ? "" : "s")").foregroundStyle(stuck ? Color.red : Color.secondary) }
                        }.font(.footnote).foregroundStyle(.secondary)
                    }
                }
                // Images to review show straight away under the steps, like the desktop's file cards,
                // instead of hiding inside the folded group.
                if !shots.isEmpty {
                    ImageStrip(keys: shots.flatMap { $0.imgs ?? [] }, pics: shots.reduce(into: [:]) { $0.merge($1.pics ?? [:]) { a, _ in a } }, sessionID: sessionID)
                }
            }
        }
    }
}

// A message waiting in the desktop's queue while Claude is busy: what it says, dimmed.
struct QueuedBubble: View {
    let item: QueueItem
    let sessionID: String

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            ImageStrip(keys: item.imgs ?? [], pics: item.pics, sessionID: sessionID)
            if let t = item.text, !t.isEmpty {
                Text(t).padding(10).background(Theme.userBubble.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
            } else if (item.imgs ?? []).isEmpty {
                Text("A message typed on the PC. The desktop app doesn't record what a waiting message says, so it shows here once Claude reads it.")
                    .font(.footnote).italic()
                    .padding(10).background(Theme.userBubble.opacity(0.4), in: RoundedRectangle(cornerRadius: 14))
            }
            HStack(spacing: 4) {
                Image(systemName: "hourglass")
                Text("Queued, waiting for Claude")
                if let d = MsgTime.parse(item.ts) { Text("· \(MsgTime.time(d))") }
            }.font(.caption).foregroundStyle(.yellow)
        }
        .opacity(0.8)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 40)
    }
}

extension Outgoing {
    // Where it is right now, in one line.
    var line: String {
        switch state {
        case .uploading: return note.map { "\($0) \(Int(progress * 100))% sent." } ?? "Sending the attachment\(files > 1 ? "s" : ""), \(Int(progress * 100))%. You can close the app."
        case .sending: return note ?? "Sending. You can close the app."
        case .sent: return isNew ? "Started." : "Sent. Waiting for it to show in the session."
        case .failed: return error ?? ""
        }
    }
}

struct OutgoingView: View {
    let o: Outgoing
    let sessionID: String
    @EnvironmentObject var store: Store

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(o.text.isEmpty ? "(attachments)" : o.text)
                .padding(10).background(Theme.userBubble.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
            if o.state == .uploading { ProgressView(value: o.progress).frame(width: 160) }
            if o.state == .failed {
                HStack {
                    Text("\(o.isNew ? "Not started" : "Not sent"): \(o.error ?? "")").font(.caption).foregroundStyle(.red)
                    Button("Retry") { store.retry(o.id) }.font(.caption.weight(.semibold))
                    Button("Dismiss") { store.dismiss(o.id) }.font(.caption)
                }
            } else {
                Text(o.line).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 40)
    }
}

// MARK: - Composer

struct Composer: View {
    let sessionID: String
    @Binding var text: String
    @Binding var files: [Attachment]
    let suggestion: String
    let send: () -> Void
    @State private var adding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !suggestion.isEmpty && text.isEmpty {
                HStack {
                    Text(suggestion).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    Spacer()
                    Button("Paste") { text = suggestion }.font(.footnote.weight(.semibold))
                }
            }
            CommandMenu(text: $text, sessionID: sessionID)
            AttachmentBar(files: $files)
            VStack(spacing: 0) {
                AttachMenu(open: $adding, files: $files, text: $text)
                HStack(alignment: .bottom, spacing: 8) {
                    AttachButton(open: $adding)
                    PasteTextView(text: $text, placeholder: suggestion.isEmpty ? "Reply to Claude" : suggestion) { files.append(contentsOf: $0) }
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                    }
                    .accessibilityLabel("Send")
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(.bar)
        // A swipe down that starts on the reply bar closes the keyboard at once, so the finger
        // never lands on keys while the keyboard is still up. In the reply box the box decides, and
        // while the "/" list is open the swipe is for scrolling it.
        .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { g in
            guard g.translation.height > 12, abs(g.translation.height) > abs(g.translation.width), SlashCommand.query(text) == nil else { return }
            let app = UIApplication.shared
            if !app.sendAction(#selector(PastingTextView.swipedDownOnBar), to: nil, from: nil, for: nil) {
                app.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        })
    }
}

// The plus beside the reply box: opens and closes the row of things to add.
struct AttachButton: View {
    @Binding var open: Bool
    var body: some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
            Image(systemName: "plus.circle").font(.system(size: 28)).foregroundStyle(open ? Theme.accent : .secondary)
                .rotationEffect(.degrees(open ? 45 : 0))
        }
        .accessibilityLabel(open ? "Close the add row" : "Add")
    }
}

// What can be added, as one row above the reply box. It is part of the reply bar, so it always sits
// above the keyboard; the system pop-up menu it replaced could open behind it.
struct AttachMenu: View {
    @Binding var open: Bool
    @Binding var files: [Attachment]
    @Binding var text: String
    @State private var picks: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showCamera = false

    var body: some View {
        // Stays in place when closed: the pickers below hang on it.
        VStack(spacing: 0) {
            if open {
                HStack(alignment: .top, spacing: 4) {
                    choice("Photos", "photo.on.rectangle") { showPhotos = true }
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        choice("Camera", "camera") { showCamera = true }
                    }
                    choice("Files", "folder") { showFiles = true }
                    choice("Paste", "doc.on.clipboard") { pasteClipboard() }
                    // Only into an empty box: a command has to be the first thing in the message.
                    choice("Skills", "slash.circle") { text = "/" }
                        .disabled(!text.isEmpty).opacity(text.isEmpty ? 1 : 0.35)
                        .accessibilityLabel("Skills and commands")
                }
                .padding(4)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                .padding(.bottom, 6)
            }
        }
        .photosPicker(isPresented: $showPhotos, selection: $picks, maxSelectionCount: 10, matching: .images)
        .onChange(of: picks) { _, items in
            guard !items.isEmpty else { return }
            Task {
                var lost = 0
                for item in items {
                    if let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d), let a = Attachment.photo(img) {
                        files.append(a)
                    } else { lost += 1 }
                }
                picks = []
                if lost > 0 { Store.shared.say("\(lost) photo\(lost == 1 ? "" : "s") could not be read, so \(lost == 1 ? "it was" : "they were") not attached. A photo still in iCloud needs a signal first.") }
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
            guard case .success(let urls) = r else {
                if case .failure(let e) = r { Store.shared.say("Not attached: \(e.localizedDescription)") }
                return
            }
            for u in urls {
                let ok = u.startAccessingSecurityScopedResource()
                defer { if ok { u.stopAccessingSecurityScopedResource() } }
                do {
                    let size = try u.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size <= 100 << 20 else { Store.shared.say("\(u.lastPathComponent) is over 100 MB, so it was not attached."); continue }
                    guard size > 0 else { Store.shared.say("\(u.lastPathComponent) is empty, so it was not attached."); continue }
                    files.append(Attachment(name: u.lastPathComponent, data: try Data(contentsOf: u), preview: nil))
                } catch { Store.shared.say("\(u.lastPathComponent) was not attached: \(error.localizedDescription)") }
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { img in if let img, let a = Attachment.photo(img) { files.append(a) } }.ignoresSafeArea()
        }
    }

    private func choice(_ name: String, _ icon: String, _ act: @escaping () -> Void) -> some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { open = false }; act() } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 20)).frame(height: 24)
                Text(name).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(Theme.accent)
            .frame(maxWidth: .infinity, minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pasteClipboard() {
        let pb = UIPasteboard.general
        if let imgs = pb.images, !imgs.isEmpty {
            for img in imgs { if let a = Attachment.photo(img, name: "pasted") { files.append(a) } }
        } else if let u = pb.url, u.isFileURL, let d = try? Data(contentsOf: u) {
            files.append(Attachment(name: u.lastPathComponent, data: d, preview: nil))
        }
    }
}

struct AttachmentBar: View {
    @Binding var files: [Attachment]
    @State private var viewing: ViewedAttachment?

    var body: some View {
        if !files.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(files) { f in
                        ZStack(alignment: .topTrailing) {
                            Group {
                                if let p = f.preview {
                                    // Tap to see it full screen, and to draw or write on it before sending.
                                    Image(uiImage: p).resizable().scaledToFill()
                                        .onTapGesture { viewing = ViewedAttachment(id: f.id, image: p) }
                                } else {
                                    VStack { Image(systemName: "doc"); Text(f.name).font(.caption2).lineLimit(2) }.padding(4)
                                }
                            }
                            .frame(width: 64, height: 64).background(Theme.card).clipShape(RoundedRectangle(cornerRadius: 8))
                            Button { files.removeAll { $0.id == f.id } } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .black.opacity(0.6))
                            }.offset(x: 4, y: -4)
                        }
                    }
                }.padding(.top, 4)
            }
            .fullScreenCover(item: $viewing) { v in
                ZoomImage(image: v.image, edit: { edited in
                    // The edited copy takes the original's place in the message.
                    guard let i = files.firstIndex(where: { $0.id == v.id }), let a = Attachment.photo(edited, name: "edited") else { return }
                    files[i] = a
                }) { viewing = nil }
            }
        }
    }
}

struct ViewedAttachment: Identifiable {
    let id: UUID
    let image: UIImage
}

struct CameraPicker: UIViewControllerRepresentable {
    let done: (UIImage?) -> Void
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let c = UIImagePickerController()
        c.sourceType = .camera
        c.delegate = context.coordinator
        return c
    }
    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(done) }
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (UIImage?) -> Void
        init(_ done: @escaping (UIImage?) -> Void) { self.done = done }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done(info[.originalImage] as? UIImage); picker.dismiss(animated: true)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil); picker.dismiss(animated: true) }
    }
}

// MARK: - Images from the transcript

final class ImageCache {
    static let shared = NSCache<NSString, UIImage>()
}

struct ImageStrip: View {
    let keys: [String]
    let pics: [String: Pic]?
    let sessionID: String
    var body: some View {
        if !keys.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(keys, id: \.self) { RemoteImage(sessionID: sessionID, key: $0, pic: pics?[$0]) }
            }
        }
    }
}

struct RemoteImage: View {
    let sessionID: String
    let key: String
    let pic: Pic?
    @State private var loaded: (key: NSString, image: UIImage)?
    @State private var missing = false
    @State private var tries = 0
    @State private var full = false
    // Set by the session screen: the viewer is shown from there, above the message list, so a
    // refresh that rebuilds this row while Claude is writing cannot close it.
    @Environment(\.openImage) private var openImage

    private var cacheKey: NSString { (pic?.v ?? "\(sessionID)/\(key)") as NSString }
    private var image: UIImage? { loaded?.key == cacheKey ? loaded?.image : ImageCache.shared.object(forKey: cacheKey) }
    // Leaving the app cuts off whatever was loading, so a picture that fails is asked for again a few
    // times. One the PC says it no longer has is not.
    private func load() async {
        let ck = cacheKey
        missing = false
        for pause in [0, 1, 3, 10] {
            if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
            if Task.isCancelled || image != nil { return }
            do {
                guard let img = UIImage(data: try await API.shared.imageData(session: sessionID, key: key, v: pic?.v)) else { break }
                ImageCache.shared.setObject(img, forKey: ck)
                loaded = (ck, img)
                return
            } catch is APIError { break } catch {}
        }
        if !Task.isCancelled { missing = true }
    }

    // The space the picture takes, the same before and after it loads, so the text around it never
    // moves. When the PC can't tell its shape, a standard box that the picture then fits inside.
    private var box: CGSize {
        guard let w = pic?.w, let h = pic?.h, w > 0, h > 0 else { return CGSize(width: 320, height: 200) }
        let k = min(320 / w, 320 / h)
        return CGSize(width: w * k, height: h * k)
    }

    var body: some View {
        Color.clear
            .aspectRatio(box, contentMode: .fit)
            .frame(maxWidth: box.width)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Theme.card.overlay { if missing { Image(systemName: "photo").foregroundStyle(.secondary) } else { ProgressView() } }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
            .onTapGesture {
                guard let image else { if missing { tries += 1 }; return }
                if let openImage { openImage(image) } else { full = true }
            }
            .task(id: "\(cacheKey) \(tries)") { await load() }
            .fullScreenCover(isPresented: $full) {
                ZoomImage(image: image) { full = false }
            }
    }
}


// Message times, always in Melbourne time, small and muted like the desktop app.
enum MsgTime {
    static let tz = TimeZone(identifier: "Australia/Melbourne") ?? .current
    private static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
    private static let isoPlain = ISO8601DateFormatter()
    static func parse(_ s: String?) -> Date? { guard let s else { return nil }; return iso.date(from: s) ?? isoPlain.date(from: s) }
    private static var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = tz; return c }
    static func time(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_AU"); f.timeZone = tz; f.dateFormat = "h:mm a"
        return f.string(from: d).lowercased()
    }
    // Session list: time if today, "Yesterday", weekday within a week, else "26 Nov".
    static func listStamp(_ d: Date) -> String {
        if cal.isDateInToday(d) { return time(d) }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_AU"); f.timeZone = tz
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: Date())).day ?? 99
        f.dateFormat = days < 7 ? "EEEE" : (cal.component(.year, from: d) == cal.component(.year, from: Date()) ? "d MMM" : "d MMM yyyy")
        return f.string(from: d)
    }

    // "Today", "Yesterday" or "Thu 26 Nov" when this block starts a new day.
    static func dayChange(_ d: Date?, _ prev: Date?) -> String? {
        guard let d else { return nil }
        if let prev, cal.isDate(d, inSameDayAs: prev) { return nil }
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_AU"); f.timeZone = tz
        f.dateFormat = cal.component(.year, from: d) == cal.component(.year, from: Date()) ? "EEE d MMM" : "EEE d MMM yyyy"
        return f.string(from: d)
    }
}

struct TimeLabel: View {
    let ts: String?
    var body: some View {
        if let d = MsgTime.parse(ts) { Text(MsgTime.time(d)).font(.caption2).foregroundStyle(.tertiary) }
    }
}

// "Archiving on your PC…" while the desktop carries it out, or why it failed.
struct PendingNote: View {
    let action: String
    let error: String?
    var body: some View {
        let archive = action == "archive"
        if let error {
            Text((archive ? "Archive failed: " : "Restore failed: ") + error).font(.footnote).foregroundStyle(.red)
        } else {
            Text(archive ? "Archiving on your PC…" : "Restoring on your PC…").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

// A tapped link to a file on the PC, on its way to the viewer.
struct LinkedFile: Equatable {
    let id = UUID()
    var name: String
    var key: String?      // once the PC has said which file it is
    var error: String?

    // A path: no scheme at all, a drive letter (C:/…), or file://. "#…" alone is a link inside the app.
    static func isFile(_ u: URL) -> Bool {
        guard let s = u.scheme else { return !u.path.isEmpty && u.host == nil }
        // "server.js:42" reads as a scheme "server.js": a file and its line.
        if s.contains("."), u.absoluteString.dropFirst(s.count + 1).allSatisfy({ $0.isNumber || $0 == "-" || $0 == ":" }) { return true }
        return s.count == 1 || s.lowercased() == "file"
    }
}

private struct LinkedFileNote: View {
    let link: LinkedFile
    let sessionID: String
    let close: () -> Void
    @ObservedObject private var fetch = FileFetch.shared
    var body: some View {
        let done = link.key.flatMap { fetch.progress["\(sessionID)/\($0)"] } ?? 0
        HStack(spacing: 10) {
            if link.error == nil { ProgressView() } else { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            VStack(alignment: .leading, spacing: 2) {
                Text(link.name).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(link.error ?? (done > 0 ? "Downloading… \(Int(done * 100))%" : "Opening…")).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }.padding(.vertical, 8)
            Spacer(minLength: 0)
            Button(action: close) { Image(systemName: "xmark").font(.footnote.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .buttonStyle(.plain).accessibilityLabel("Dismiss")
        }
        .padding(.leading, 12)
        .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 6)
        .padding(.horizontal, 12).padding(.top, 6)
    }
}

// Files Claude sent with SendUserFile: images inline (tap to zoom), anything else a card that
// downloads the file from the PC and opens it in Quick Look (share, save, print from there).
struct SentFiles: View {
    let files: [Message.SentFile]
    let sessionID: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(files, id: \.k) { f in
                if f.image { RemoteImage(sessionID: sessionID, key: f.k, pic: f.pic) }
                else { FileCard(file: f, sessionID: sessionID) }
            }
        }
    }
}

struct FileCard: View {
    let file: Message.SentFile
    let sessionID: String
    @ObservedObject private var fetch = FileFetch.shared
    @State private var error: String?
    @Environment(\.openFile) private var openFile
    private var done: Double? { fetch.progress["\(sessionID)/\(file.k)"] }
    private var isVideo: Bool { FileViewer.isVideo(file.name) }
    private var status: String {
        if let done { return done > 0 ? "Downloading… \(Int(done * 100))%" : "Downloading…" }
        let size = file.size.map { ", " + ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""
        return error ?? ((isVideo ? "Tap to play" : "Tap to open") + size)
    }

    var body: some View {
        Button { Task { await open() } } label: {
            HStack(spacing: 10) {
                Image(systemName: isVideo ? "play.rectangle.fill" : "doc.fill").font(.title2).frame(width: 32).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name).font(.subheadline.weight(.medium)).lineLimit(2).foregroundStyle(.primary)
                    Text(status).font(.caption).monospacedDigit().foregroundStyle(error == nil || done != nil ? Color.secondary : Color.red)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    private func open() async {
        guard done == nil else { return }   // already on its way
        error = nil
        do { openFile?(try await FileFetch.shared.get(file, session: sessionID)) } catch { self.error = error.localizedDescription }
    }
}

// Presses the desktop's Stop button for this session, like Esc on the PC.
struct StopButton: View {
    let sessionID: String
    @State private var busy = false
    @State private var msg: String?
    var body: some View {
        HStack(spacing: 6) {
            if let msg { Text(msg).font(.caption).foregroundStyle(.orange).lineLimit(2) }
            Button {
                busy = true; msg = nil
                Task {
                    do {
                        let r = try await API.shared.stop(sessionID)
                        if r.ok != true { msg = r.error ?? "Could not stop" }
                        else if let n = r.note { msg = n }
                    } catch { msg = error.localizedDescription }
                    busy = false
                }
            } label: {
                Label(busy ? "Stopping…" : "Stop", systemImage: "stop.fill")
            }
            .buttonStyle(.bordered).tint(.red).controlSize(.small).disabled(busy)
        }
    }
}


// Claude is waiting on the owner: a bold card, not a small note, so it is not missed.
struct NeedsYouCard: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Claude needs your answer", systemImage: "exclamationmark.bubble.fill")
                .font(.subheadline.weight(.bold)).foregroundStyle(.black)
            Text(text).font(.body).foregroundStyle(.black)
            Text("Reply below, or answer on your PC.").font(.caption).foregroundStyle(.black.opacity(0.7))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.yellow, in: RoundedRectangle(cornerRadius: 14))
    }
}

// The session broke off in the middle of its work (Claude was signed out, a limit, no internet), which looked like an end.
struct StoppedCard: View {
    let why: String
    let sent: Bool      // something is on its way to it already
    let go: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Label("This session stopped halfway", systemImage: "exclamationmark.bubble.fill").font(.subheadline.weight(.bold))
                Text(why).font(.footnote)
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if !sent {
                Button("Continue", action: go).font(.subheadline.weight(.semibold)).foregroundStyle(.yellow)
                    .padding(.horizontal, 14).padding(.vertical, 9).background(.black, in: Capsule()).buttonStyle(.plain)
            }
        }
        .foregroundStyle(.black)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.yellow, in: RoundedRectangle(cornerRadius: 14))
    }
}

// Knows whether the reader is at the end of the list, and keeps a list that was at its end there. Only
// a scroll by hand leaves the end; a new message, the keyboard or a growing reply box never does.
private struct EndWatcher: View {
    @Binding var atEnd: Bool
    let hand: ScrollHand
    let toEnd: () -> Void
    private struct Reach: Equatable {
        var top, box, height: CGFloat   // the part of the list on screen starts at top and is box high
        var left: CGFloat { height - top - box }
    }

    var body: some View {
        GeometryReader { g in
            let seen = g.bounds(of: .scrollView) ?? .zero
            Color.clear.onChange(of: Reach(top: seen.minY, box: seen.height, height: g.size.height)) { old, new in
                hand.left = new.left
                if hand.jumping { return }
                let now = Date()
                if new.box != old.box || new.height != old.height { hand.resized = now }
                let byHand = hand.scrolling || now.timeIntervalSince(hand.resized) > 0.5
                if new.left < 60 {
                    if !atEnd { atEnd = true }
                } else if atEnd, byHand {
                    if new.top < old.top { atEnd = false }
                } else if atEnd, new.left > old.left, now.timeIntervalSince(hand.pinned) > 0.3 {
                    hand.pinned = now
                    DispatchQueue.main.async(execute: toEnd)
                }
            }
        }
    }
}

// Whether a finger is moving the list, and when the list last changed size or was put back at its end.
private final class ScrollHand {
    var scrolling = false
    var left = CGFloat.infinity   // how much of the list is below the screen
    var jumping = false   // a search result is being put in view
    var resized = Date.distantPast
    var pinned = Date.distantPast
}

private extension View {
    // iOS 17 can't tell; there a scroll counts as by hand when nothing changed size just before it.
    @ViewBuilder func watchHand(_ hand: ScrollHand) -> some View {
        if #available(iOS 18.0, *) {
            onScrollPhaseChange { _, p in hand.scrolling = p == .tracking || p == .interacting || p == .decelerating }
        } else { self }
    }
}

// Lets a picture or file deep inside the message list ask the session screen to show it full screen.
private struct OpenImageKey: EnvironmentKey {
    static let defaultValue: ((UIImage) -> Void)? = nil
}
private struct OpenFileKey: EnvironmentKey {
    static let defaultValue: ((URL) -> Void)? = nil
}
extension EnvironmentValues {
    var openImage: ((UIImage) -> Void)? {
        get { self[OpenImageKey.self] }
        set { self[OpenImageKey.self] = newValue }
    }
    var openFile: ((URL) -> Void)? {
        get { self[OpenFileKey.self] }
        set { self[OpenFileKey.self] = newValue }
    }
}
