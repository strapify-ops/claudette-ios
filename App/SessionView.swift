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

func blocks(_ msgs: [Message], working: Bool) -> [Block] {
    var out: [Block] = []
    var i = 0
    while i < msgs.count {
        let m = msgs[i]
        if m.r == "user" { out.append(.user(i, m)); i += 1; continue }
        if m.r == "asst" || m.r == "file" { out.append(.asst(i, m)); i += 1; continue } // files Claude sent show inline, like a reply
        if m.r == "ask" || m.r == "wrap" { out.append(.card(i, m)); i += 1; continue }
        let start = i
        var run: [Message] = []
        let own: Set<String> = ["user", "asst", "file", "ask", "wrap"]
        while i < msgs.count, !own.contains(msgs[i].r) { run.append(msgs[i]); i += 1 }
        out.append(.steps(start, run, live: working && i == msgs.count))
    }
    return out
}

struct SessionView: View {
    let id: String
    @EnvironmentObject var store: Store
    @State private var detail: Detail?
    @State private var error: String?
    @State private var text = ""
    @State private var files: [Attachment] = []
    @State private var suggestion = ""
    @State private var suggestKey = ""
    @State private var lastSig = ""
    @FocusState private var focused: Bool
    @State private var viewing: ViewedAttachment?   // the picture open full screen, if any
    @Environment(\.scenePhase) private var scenePhase
    // Bumped when the app comes back to the front: rebuilding the list fixes iOS leaving it
    // pushed up with an empty grey area until the owner scrolled (29 Nov).
    @State private var listID = 0

    private var session: Session? { detail?.session ?? store.session(id) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {   // not Lazy: lazy rows guessed their heights and the bottom jump landed on blank space
                    if let d = detail {
                        if d.total > d.messages.count {
                            Text("Showing the last \(d.messages.count) of \(d.total)").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                        }
                        let bs = blocks(d.messages, working: d.session.isWorking)
                        ForEach(Array(bs.enumerated()), id: \.element.key) { n, b in
                            if let day = MsgTime.dayChange(b.date, n > 0 ? bs[n - 1].date : nil) {
                                Text(day).font(.caption2.weight(.medium)).foregroundStyle(.tertiary)
                                    .frame(maxWidth: .infinity).padding(.vertical, 4)
                            }
                            BlockView(block: b, sessionID: id)
                        }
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
                        } else if let n = d.session.needsAction, !n.isEmpty {
                            NeedsYouCard(text: n)
                        }
                    } else if let error {
                        Text(error).foregroundStyle(.orange)
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(40)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 12).padding(.top, 8)
                .id(listID)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .background(Theme.bg)
            .safeAreaInset(edge: .bottom) {
                Composer(text: $text, files: $files, suggestion: suggestion) {
                    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !t.isEmpty || !files.isEmpty else { return }
                    store.send(to: id, text: t, files: files)
                    text = ""
                    files = []
                    suggestion = ""
                    withAnimation { proxy.scrollTo("end", anchor: .bottom) }
                }
            }
            .onChange(of: lastSig) { old, _ in
                if old.isEmpty { proxy.scrollTo("end", anchor: .bottom) } else { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                listID += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
        .environment(\.openImage, { viewing = ViewedAttachment(id: UUID(), image: $0) })
        .fullScreenCover(item: $viewing) { v in
            ZoomImage(image: v.image) { viewing = nil }
        }
        .navigationTitle(session?.title ?? "Session")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if let s = session {
                        Text([s.model, s.effort].compactMap { $0 }.joined(separator: " · "))
                        if let p = s.pending, s.pendingError != nil {
                            Button("Try \(p == "archive" ? "archiving" : "restoring") again") { Task { try? await API.shared.archive(id, "cancel"); act(p) } }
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
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .onAppear { (text, files) = Drafts.load(id) }
        .onChange(of: text) { _, t in Drafts.save(id, text: t, files: files) }
        .onChange(of: files.map(\.id)) { _, _ in Drafts.save(id, text: text, files: files) }
        .task(id: id) {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    @ViewBuilder private func modelButton(_ m: CatalogModel, _ cur: CatalogModel?) -> some View {
        Button { if let mid = m.id { store.send(to: id, text: "/model \(mid)", files: []) } } label: {
            if m.key == cur?.key { Label(m.name, systemImage: "checkmark") } else { Text(m.name) }
        }
    }

    private func act(_ action: String) {
        Task { try? await API.shared.archive(id, action); await store.loadList(); await load() }
    }

    private func load() async {
        do {
            let d = try await API.shared.detail(id)
            detail = d
            error = nil
            store.reconcile(id, with: d.messages)
            let sig = "\(d.total)|\(d.messages.last?.ts ?? "")|\(d.session.isWorking)|\(store.outgoing[id]?.count ?? 0)"
            if sig != lastSig { lastSig = sig }
            await loadSuggestion(d)
        } catch {
            if (error as? URLError)?.code == .cancelled || error is CancellationError { return }
            self.error = error.localizedDescription
        }
    }

    private func loadSuggestion(_ d: Detail) async {
        guard !d.session.isWorking, d.messages.last(where: { $0.r == "user" || $0.r == "asst" })?.r == "asst" else {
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

    var body: some View {
        switch block {
        case .user(_, let m):
            VStack(alignment: .trailing, spacing: 6) {
                ImageStrip(keys: m.imgs ?? [], sessionID: sessionID)
                if let t = Optional(cleanAttachmentLines(m.t ?? "", hasImages: !(m.imgs ?? []).isEmpty)), !t.isEmpty {
                    Text(t)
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
                    if let c = m.t, !c.isEmpty { Text(c).font(.subheadline).foregroundStyle(.secondary) }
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
            let shots = run.filter { $0.r == "shot" }.flatMap { $0.imgs ?? [] }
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
                                } else if x.r == "shot" {
                                    // Tool-result images belong to their step, like the desktop: only seen when expanded.
                                    ImageStrip(keys: x.imgs ?? [], sessionID: sessionID)
                                }
                            }
                        }.padding(.top, 4)
                    } label: {
                        HStack(spacing: 4) {
                            Text(live ? "Working · \(tools.last?.short ?? tools.last?.name ?? "")" : "\(tools.count) step\(tools.count == 1 ? "" : "s")")
                            if errs > 0 { Text("· \(errs) error\(errs == 1 ? "" : "s")").foregroundStyle(stuck ? Color.red : Color.secondary) }
                            if !shots.isEmpty { Image(systemName: "photo").font(.caption2) }
                        }.font(.footnote).foregroundStyle(.secondary)
                    }
                } else if !shots.isEmpty {
                    DisclosureGroup(isExpanded: $open) { ImageStrip(keys: shots, sessionID: sessionID) } label: {
                        Text("\(shots.count) tool image\(shots.count == 1 ? "" : "s")").font(.footnote).foregroundStyle(.secondary)
                    }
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
            ImageStrip(keys: item.imgs ?? [], sessionID: sessionID)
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

struct OutgoingView: View {
    let o: Outgoing
    let sessionID: String
    @EnvironmentObject var store: Store

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(o.text.isEmpty ? "(attachments)" : o.text)
                .padding(10).background(Theme.userBubble.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
            switch o.state {
            case .uploading:
                ProgressView(value: o.progress).frame(width: 160)
                Text("Uploading \(Int(o.progress * 100))%. Keep CodeBypass open.").font(.caption).foregroundStyle(.orange)
            case .sending:
                Text("Sending…").font(.caption).foregroundStyle(.secondary)
            case .sent:
                Text("Sent. Waiting for it to show in the session.").font(.caption).foregroundStyle(.secondary)
            case .failed:
                HStack {
                    Text("Not sent: \(o.error ?? "")").font(.caption).foregroundStyle(.red)
                    Button("Retry") { store.retry(sessionID, o.id) }.font(.caption.weight(.semibold))
                    Button("Dismiss") { store.dismiss(sessionID, o.id) }.font(.caption)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 40)
    }
}

// MARK: - Composer

struct Composer: View {
    @Binding var text: String
    @Binding var files: [Attachment]
    let suggestion: String
    let send: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !suggestion.isEmpty && text.isEmpty {
                HStack {
                    Text(suggestion).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    Spacer()
                    Button("Paste") { text = suggestion }.font(.footnote.weight(.semibold))
                }
            }
            AttachmentBar(files: $files)
            HStack(alignment: .bottom, spacing: 8) {
                AttachMenu(files: $files)
                PasteTextView(text: $text, placeholder: suggestion.isEmpty ? "Reply to Claude" : suggestion) { files.append(contentsOf: $0) }
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(.bar)
        // A swipe down that starts on the reply bar closes the keyboard at once, so the finger
        // never lands on keys while the keyboard is still up.
        .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { g in
            if g.translation.height > 12, abs(g.translation.height) > abs(g.translation.width) {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        })
    }
}

struct AttachMenu: View {
    @Binding var files: [Attachment]
    @State private var picks: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showCamera = false

    var body: some View {
        Menu {
            Button { showPhotos = true } label: { Label("Photos", systemImage: "photo.on.rectangle") }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { showCamera = true } label: { Label("Camera", systemImage: "camera") }
            }
            Button { showFiles = true } label: { Label("Files", systemImage: "folder") }
            Button { pasteClipboard() } label: { Label("Paste", systemImage: "doc.on.clipboard") }
        } label: {
            Image(systemName: "plus.circle").font(.system(size: 28)).foregroundStyle(.secondary)
        }
        .photosPicker(isPresented: $showPhotos, selection: $picks, maxSelectionCount: 10, matching: .images)
        .onChange(of: picks) { _, items in
            guard !items.isEmpty else { return }
            Task {
                for item in items {
                    if let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d), let a = Attachment.photo(img) {
                        files.append(a)
                    }
                }
                picks = []
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
            guard case .success(let urls) = r else { return }
            for u in urls {
                let ok = u.startAccessingSecurityScopedResource()
                defer { if ok { u.stopAccessingSecurityScopedResource() } }
                if let d = try? Data(contentsOf: u) {
                    files.append(Attachment(name: u.lastPathComponent, data: d, preview: nil))
                }
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { img in if let img, let a = Attachment.photo(img) { files.append(a) } }.ignoresSafeArea()
        }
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
    let sessionID: String
    var body: some View {
        if !keys.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(keys, id: \.self) { RemoteImage(sessionID: sessionID, key: $0) }
            }
        }
    }
}

struct RemoteImage: View {
    let sessionID: String
    let key: String
    @State private var image: UIImage?
    @State private var full = false
    // Set by the session screen: the viewer is shown from there, above the message list, so a
    // refresh that rebuilds this row while Claude is writing cannot close it.
    @Environment(\.openImage) private var openImage

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxWidth: 320, maxHeight: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .onTapGesture { if let openImage { openImage(image) } else { full = true } }
            } else {
                RoundedRectangle(cornerRadius: 10).fill(Theme.card).frame(width: 160, height: 100)
                    .overlay(ProgressView())
            }
        }
        .task(id: key) {
            let ck = "\(sessionID)/\(key)" as NSString
            if let c = ImageCache.shared.object(forKey: ck) { image = c; return }
            if let d = try? await API.shared.imageData(session: sessionID, key: key), let img = UIImage(data: d) {
                ImageCache.shared.setObject(img, forKey: ck)
                image = img
            }
        }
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

// Files Claude sent with SendUserFile: images inline (tap to zoom), anything else a card that
// downloads the file from the PC and opens it in Quick Look (share, save, print from there).
struct SentFiles: View {
    let files: [Message.SentFile]
    let sessionID: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(files, id: \.k) { f in
                if f.image { RemoteImage(sessionID: sessionID, key: f.k) }
                else { FileCard(file: f, sessionID: sessionID) }
            }
        }
    }
}

struct FileCard: View {
    let file: Message.SentFile
    let sessionID: String
    @State private var url: URL?
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        Button { Task { await open() } } label: {
            HStack(spacing: 10) {
                Image(systemName: "doc.fill").font(.title2).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name).font(.subheadline.weight(.medium)).lineLimit(2).foregroundStyle(.primary)
                    Text(error ?? (loading ? "Downloading…" : "Tap to open")).font(.caption).foregroundStyle(error == nil ? Color.secondary : Color.red)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .sheet(item: Binding(get: { url.map(PreviewItem.init) }, set: { if $0 == nil { url = nil } })) { item in
            QuickLook(url: item.url).ignoresSafeArea()
        }
    }

    private func open() async {
        loading = true; error = nil
        defer { loading = false }
        do {
            let d = try await API.shared.imageData(session: sessionID, key: file.k)
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sent-\(file.k)", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let u = dir.appendingPathComponent(file.name)
            try d.write(to: u, options: .atomic)
            url = u
        } catch { self.error = error.localizedDescription }
    }
}

struct PreviewItem: Identifiable { let url: URL; var id: String { url.path } }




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

// Lets a picture deep inside the message list ask the session screen to show it full screen.
private struct OpenImageKey: EnvironmentKey {
    static let defaultValue: ((UIImage) -> Void)? = nil
}
extension EnvironmentValues {
    var openImage: ((UIImage) -> Void)? {
        get { self[OpenImageKey.self] }
        set { self[OpenImageKey.self] = newValue }
    }
}
