import SwiftUI

struct SetupView: View {
    @EnvironmentObject var store: Store
    @State private var server = Keychain.get("server") ?? ""
    @State private var token = ""
    @State private var checking = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section { PairView().padding(.vertical, 6) }
                Section {
                    Button { store.startDemo() } label: { Label("Try the demo", systemImage: "play.circle") }
                } footer: {
                    Text("See how it works with sample sessions. No PC needed and nothing is sent anywhere.")
                }
                Section {
                    DisclosureGroup("Advanced: address and token") {
                    TextField("http://100.x.x.x:8787", text: $server)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Access token", text: $token)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    if let error { Text(error).foregroundStyle(.red) }
                    Button(checking ? "Checking…" : "Sign in") { Task { await check() } }
                        .disabled(checking || server.isEmpty || token.isEmpty)
                    }
                } footer: {
                    Text("Advanced is for a PC you set up by hand: its address over Tailscale and the token from its config.json.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("CodeBypass")
        }
    }

    private func check() async {
        checking = true
        defer { checking = false }
        store.signIn(server: server, token: token)
        do {
            _ = try await API.shared.sessions()
            error = nil
        } catch {
            self.error = error.localizedDescription
            store.signOut()
        }
    }
}

struct SessionListView: View {
    @EnvironmentObject var store: Store
    @State private var tab = 0
    @State private var query = ""
    @State private var found: SearchReply?      // sessions whose messages hold the words
    @State private var searching = false
    @State private var searchError: String?

    private var canSearch: Bool { query.split(whereSeparator: \.isWhitespace).contains { $0.filter { $0.isLetter || $0.isNumber }.count > 1 } }
    private var hits: [(hit: SearchHit, s: Session)] {
        guard canSearch else { return [] }
        return (found?.hits ?? []).compactMap { h in store.session(h.id).map { (hit: h, s: $0) } }
            .filter { tab == 2 ? $0.s.archived : (!$0.s.archived && $0.s.isScheduled == (tab == 1)) }
    }

    // Asks the PC once typing pauses, and again while it is still reading older chats.
    private func search() async {
        guard canSearch else { found = nil; searching = false; searchError = nil; return }
        searching = true
        do {
            try await Task.sleep(nanoseconds: 300_000_000)
            while true {
                let r = try await API.shared.search(query)
                try Task.checkCancellation()
                found = r; searchError = nil; searching = false
                guard (r.left ?? 0) > 0 else { return }
                try await Task.sleep(nanoseconds: 2_000_000_000)
            }
        } catch {
            if Task.isCancelled { return }   // more was typed: the next search has taken over
            found = nil; searching = false
            searchError = error.localizedDescription
        }
    }

    @ViewBuilder private var messageResults: some View {
        Section {
            ForEach(hits, id: \.hit.id) { x in
                Button { store.open(x.hit) } label: { SearchHitRow(hit: x.hit, session: x.s) }
                    .buttonStyle(.plain)
                    .listRowBackground(Theme.card)
            }
            if let e = searchError {
                Text("Couldn't search messages: \(e)").font(.footnote).foregroundStyle(.orange).listRowBackground(Theme.card)
            } else if searching && hits.isEmpty {
                HStack(spacing: 8) { ProgressView(); Text("Searching messages…").foregroundStyle(.secondary) }.font(.footnote).listRowBackground(Theme.card)
            } else if hits.isEmpty {
                Text("No messages match").font(.footnote).foregroundStyle(.secondary).listRowBackground(Theme.card)
            }
            if let t = found?.totals, t.count == 3 {
                if t[tab] > hits.count, !hits.isEmpty {
                    Text("The newest \(hits.count) of \(t[tab]) chats. Add a word to narrow it down.").font(.footnote).foregroundStyle(.secondary).listRowBackground(Theme.card)
                }
                let others = [0, 1, 2].filter { $0 != tab && t[$0] > 0 }
                if !others.isEmpty {
                    HStack(spacing: 20) {
                        ForEach(others, id: \.self) { i in
                            Button("\(t[i]) in \(["Active", "Scheduled", "Archived"][i])") { tab = i }.buttonStyle(.borderless)
                        }
                    }.font(.footnote.weight(.medium)).listRowBackground(Theme.card)
                }
            }
        } header: { Text("Messages") } footer: {
            if let n = found?.left, n > 1 { Text("Your PC is still reading older chats, \(n) to go.") }
        }
    }

    private var rows: [Session] {
        store.sessions
            // Active = sessions you started; Scheduled = runs a scheduled task started by itself.
            .filter { tab == 2 ? $0.archived : (!$0.archived && $0.isScheduled == (tab == 1)) }
            .filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || ($0.summary ?? "").localizedCaseInsensitiveContains(query) }
            .sorted { ($0.lastMessageAt ?? $0.activity ?? 0) > ($1.lastMessageAt ?? $1.activity ?? 0) }
    }

    // Collapsed group parents, kept across launches (comma-separated ids).
    @AppStorage("collapsedGroups") private var collapsedRaw = ""
    private var collapsed: Set<String> { Set(collapsedRaw.split(separator: ",").map(String.init)) }
    private func toggle(_ id: String) {
        var c = collapsed
        if c.contains(id) { c.remove(id) } else { c.insert(id) }
        collapsedRaw = c.sorted().joined(separator: ",")
    }

    // Sessions grouped under the session that started or forked them (like the desktop sidebar).
    // A child whose parent is not in this tab shows at the top level. Search shows a flat list.
    private var tree: [(s: Session, depth: Int, childCount: Int)] {
        let list = rows
        if !query.isEmpty { return list.map { (s: $0, depth: 0, childCount: 0) } }
        let ids = Set(list.map(\.id))
        var kids: [String: [Session]] = [:]
        var roots: [Session] = []
        for s in list {
            if let p = s.parent, p != s.id, ids.contains(p) { kids[p, default: []].append(s) } else { roots.append(s) }
        }
        func latest(_ s: Session, _ seen: Set<String>) -> Double {
            (kids[s.id] ?? []).filter { !seen.contains($0.id) }
                .map { latest($0, seen.union([s.id])) }
                .reduce(s.lastMessageAt ?? s.activity ?? 0, max)
        }
        func count(_ id: String, _ seen: Set<String>) -> Int {
            (kids[id] ?? []).filter { !seen.contains($0.id) }.reduce(0) { $0 + 1 + count($1.id, seen.union([id])) }
        }
        var out: [(s: Session, depth: Int, childCount: Int)] = []
        func walk(_ s: Session, _ d: Int, _ seen: Set<String>) {
            out.append((s: s, depth: d, childCount: count(s.id, [])))
            if collapsed.contains(s.id) { return }
            for k in (kids[s.id] ?? []) where !seen.contains(k.id) { walk(k, d + 1, seen.union([s.id])) }
        }
        for r in roots.sorted(by: { latest($0, []) > latest($1, []) }) { walk(r, 0, []) }
        return out
    }

    var body: some View {
        List {
            if let e = store.listError {
                Text(e).font(.footnote).foregroundStyle(.orange).listRowBackground(Theme.card)
            }
            if store.lastLoad == nil && store.listError == nil && query.isEmpty {
                LoadingNote(watch: store.watch, title: store.sessions.isEmpty ? "Loading your sessions" : "Updating").listRowBackground(Theme.card)
            }
            if let l = store.pcLogin, !l.out { SignInCard(l: l).listRowBackground(Theme.card) }
            ForEach(store.healthProblems, id: \.self) { p in
                Label(p, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange).listRowBackground(Theme.card)
            }
            if let n = store.pushNote {
                Text(n).font(.footnote).foregroundStyle(.secondary).listRowBackground(Theme.card)
            }
            if let n = store.popupNote {
                Text(n).font(.footnote).foregroundStyle(.secondary).listRowBackground(Theme.card)
            }
            ForEach(store.popups) { p in
                PopupCard(p: p).listRowBackground(Color.yellow.opacity(0.18))
            }
            if tab == 0 {
                ForEach(store.pendingNew) { p in
                    NavigationLink(value: OutJob.newRoute + p.id.uuidString) { PendingNewRow(p: p) }
                        .listRowBackground(p.state == .failed ? Color.red.opacity(0.28) : Theme.card)
                        .swipeActions { if p.state == .failed { Button("Dismiss", role: .destructive) { store.dismiss(p.id) } } }
                }
            }
            ForEach(tree, id: \.s.id) { item in
                let s = item.s
                NavigationLink(value: s.id) {
                    HStack(spacing: 2) {
                        // Fixed gutter on every row: the group arrow sits in it, so parent titles line up with the rest.
                        Group {
                            if item.childCount > 0 {
                                Button { toggle(s.id) } label: {
                                    Image(systemName: collapsed.contains(s.id) ? "chevron.right" : "chevron.down")
                                        .font(.caption.weight(.semibold)).foregroundStyle(Color(white: 0.55))
                                        .frame(width: 20, height: 22).contentShape(Rectangle())
                                }.buttonStyle(.borderless).tint(Color(white: 0.55))
                            } else { Color.clear }
                        }.frame(width: 20)
                        SessionRow(s: s, childCount: collapsed.contains(s.id) ? item.childCount : 0)
                    }
                    .padding(.leading, CGFloat(item.depth) * 22)
                }
                    .listRowInsets(EdgeInsets(top: 8, leading: 2, bottom: 8, trailing: 16))
                    .listRowBackground(Theme.card)
                    .swipeActions {
                        Button(s.archived ? "Restore" : "Archive") {
                            Task { await store.archive(s.id, s.archived ? "unarchive" : "archive") }
                        }.tint(s.archived ? .blue : .gray)
                    }
            }
            if rows.isEmpty && store.lastLoad != nil && !canSearch {
                Text(query.isEmpty ? "No sessions" : "Nothing matches").foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
            if canSearch { messageResults }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .searchable(text: $query, prompt: "Search titles and messages")
        .autocorrectionDisabled()
        .task(id: query) { await search() }
        .refreshable { await store.loadList(); await store.checkPopups() }
        .safeAreaInset(edge: .top) {
            VStack(spacing: 0) {
                Picker("", selection: $tab) { Text("Active").tag(0); Text("Scheduled").tag(1); Text("Archived").tag(2) }
                    .pickerStyle(.segmented).padding(.horizontal).padding(.bottom, 6)
                StaleNote(watch: store.watch).padding(.bottom, 6)
                // Nothing runs on the PC until he has done this, so it stays in view while the list scrolls.
                if let l = store.pcLogin, l.out {
                    SignInCard(l: l).padding(.horizontal, 12).padding(.vertical, 9)
                        .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal, 12).padding(.bottom, 6)
                }
                OnPCNote().padding(.bottom, OnPC.shared.page == nil && OnPC.shared.error == nil ? 0 : 6)
            }.background(Theme.bg, ignoresSafeAreaEdges: .horizontal)   // not upwards: there it hid the title on an iPhone with the camera on top
        }
        .overlay(alignment: .bottomTrailing) {
            if query.isEmpty {   // it would cover the search results
                Button { store.showNew = true } label: {
                    Label("New", systemImage: "plus").font(.headline)
                        .padding(.horizontal, 18).padding(.vertical, 12)
                        .background(Theme.accent, in: Capsule()).foregroundStyle(.white)
                }
                .padding(20)
            }
        }
        .navigationTitle("CodeBypass")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { UsageButton() }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Text("CodeBypass \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
                    if Pairing.isPaired {
                        Text("Paired with \(Keychain.get("pcName") ?? "your PC")")
                        Text(Transport.shared.route == .relay ? "Connected through the relay (encrypted end to end)" : "Connected directly to your PC")
                    }
                    Button { Task { await store.checkPopups(say: true) } } label: { Label("Popups on my PC", systemImage: "macwindow.badge.plus") }
                    if store.suggestOff {
                        Button { OnPC.shared.signInForSuggestions() } label: { Label("Turn suggested replies back on", systemImage: "text.badge.plus") }
                    }
                    if Demo.on {
                        Button("Leave the demo") { store.leaveDemo() }
                    } else {
                        Button(Pairing.isPaired ? "Unpair this phone" : "Sign out", role: .destructive) { store.signOut() }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $store.showNew) { NewSessionView() }
    }
}

struct SessionRow: View {
    let s: Session
    var childCount = 0

    private var status: (String, Color)? {
        if let p = s.pending { return (s.pendingError.map { "Archive failed: \($0)" } ?? (p == "archive" ? "Archiving…" : "Restoring…"), s.pendingError == nil ? .secondary : .red) }
        if s.isWorking { return ("Working…", Theme.accent) }
        if let n = s.needsAction, !n.isEmpty { return (s.stopped == nil ? "Needs you: \(n)" : n, .yellow) }
        return nil
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(s.isWorking ? Theme.accent : (s.needsAction ?? "").isEmpty ? Color.clear : .yellow)
                .frame(width: 8, height: 8).padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    if s.kind != nil { Image(systemName: "arrow.triangle.branch").font(.caption).foregroundStyle(Color(white: 0.45)) }
                    Text(s.title).font(.body.weight(.medium)).lineLimit(2)
                    Spacer(minLength: 6)
                    if let d = s.lastActive { Text(MsgTime.listStamp(d)).font(.caption).foregroundStyle(.tertiary) }
                }
                if let st = status {
                    Text(st.0).font(.footnote).foregroundStyle(st.1).lineLimit(2)
                } else if let sum = s.summary, !sum.isEmpty {
                    Text(sum).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(spacing: 6) {
                    if let p = s.project, !p.isEmpty { Text(p) }
                    if childCount > 0 { Text("+\(childCount) more") }
                }.font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }
}

// A popup open on the PC: its title, text and buttons; tapping one presses it on the PC.
struct PopupCard: View {
    let p: PCPopup
    @EnvironmentObject var store: Store
    @State private var busy: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: p.secure == true ? "lock.fill" : "macwindow").foregroundStyle(.yellow)
                Text(p.title?.isEmpty == false ? p.title! : "Popup").font(.subheadline.weight(.semibold)).lineLimit(2)
                Spacer(minLength: 4)
                if let a = p.app, !a.isEmpty { Text(a).font(.caption2).foregroundStyle(.tertiary) }
            }
            if let t = p.text, !t.isEmpty { Text(t).font(.footnote).foregroundStyle(.secondary) }
            ForEach(p.controls.filter { $0.kind == "check" }, id: \.name) { c in
                Button { press(c) } label: {
                    Label(c.name, systemImage: c.on == true ? "checkmark.square.fill" : "square").font(.footnote)
                }.buttonStyle(.borderless).disabled(busy != nil)
            }
            let buttons = p.controls.filter { $0.kind != "check" }
            if !buttons.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(buttons, id: \.name) { c in
                            Button { press(c) } label: {
                                HStack(spacing: 4) {
                                    if busy == c.name { ProgressView().controlSize(.mini) }
                                    Text(c.name)
                                }
                                .font(.footnote.weight(.semibold))
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(Theme.card, in: Capsule())
                            }.buttonStyle(.borderless).disabled(busy != nil)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func press(_ c: PCPopup.Control) {
        busy = c.name
        Task { await store.press(p, c); busy = nil }
    }
}

// A new session the phone sent: there at once, red with Retry / Edit / Dismiss if it failed.
struct PendingNewRow: View {
    let p: Outgoing
    @EnvironmentObject var store: Store

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if p.state == .failed {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.caption).padding(.top, 3)
            } else {
                ProgressView().controlSize(.mini).padding(.top, 3)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(p.text.isEmpty ? "(attachments)" : p.text).font(.body.weight(.medium)).lineLimit(2)
                    Spacer(minLength: 6)
                    Text(MsgTime.listStamp(p.at)).font(.caption).foregroundStyle(.tertiary)
                }
                Text(p.state == .failed ? "Not started: \(p.error ?? "")" : p.line)
                    .font(.footnote).foregroundStyle(p.state == .failed ? Color.red : Theme.accent).lineLimit(3)
                if p.state == .failed {
                    HStack(spacing: 18) {
                        Button("Retry") { store.retry(p.id) }.fontWeight(.semibold)
                        Button("Edit") { store.editNew(p.id) }
                        Button("Dismiss") { store.dismiss(p.id) }.foregroundStyle(.secondary)
                    }
                    .font(.footnote).buttonStyle(.borderless).padding(.top, 2)
                }
                Text("\(p.model ?? "") · \(p.effort ?? "")").font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }
}

struct NewSessionView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("newModel") private var model = "Opus 5.5"
    @AppStorage("newEffort") private var effort = "Medium"
    @AppStorage("newFast") private var fast = false
    @State private var text = ""
    @State private var files: [Attachment] = []
    @State private var phase: String?
    @State private var error: String?
    @State private var busy = false
    @State private var adding = false
    @State private var cursor = 0
    @State private var box = BoxHandle()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Status at the TOP: below the box it sat under the keyboard and looked like nothing happened.
                    if busy || error != nil {
                        HStack(alignment: .top, spacing: 10) {
                            if busy { ProgressView() } else { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                            Text(error ?? phase ?? "Sending…")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(error == nil ? Color.primary : Color.red)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                    }
                    ModelPicker(catalog: store.catalog, model: $model, effort: $effort, fast: $fast)
                    AttachmentBar(files: $files)
                    VStack(spacing: 0) {
                        AttachMenu(open: $adding, files: $files, box: box)
                        // Same box as the reply composer: attach menu (photos, files, camera) and Paste of images/files.
                        HStack(alignment: .bottom, spacing: 8) {
                            AttachButton(open: $adding)
                            PasteTextView(text: $text, cursor: $cursor, handle: box, placeholder: "What should Claude do?", maxLines: 12) { files.append(contentsOf: $0) }
                                .frame(minHeight: 90, alignment: .top)
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                            Button { Task { await start() } } label: {
                                Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                            }
                            .accessibilityLabel("Start the session")
                            .disabled(!canStart)
                        }
                    }
                }
                .padding()
            }
            // Right above the keyboard: on the page it pushed the box under it, and a long text pushed the list out of sight.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                CommandMenu(typed: SlashCommand.typed(text, at: cursor), box: box, sessionID: nil, tallest: 184, resized: box.showCursor)
                    .padding(.horizontal).padding(.vertical, 6).background(Theme.bg)
            }
            .background(Theme.bg)
            .navigationTitle("New session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start") { Task { await start() } }
                        .disabled(!canStart)
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onAppear { (text, files) = Drafts.load("new") }
        .onChange(of: text) { _, t in Drafts.save("new", text: t, files: files) }
        .onChange(of: files.map(\.id)) { _, _ in Drafts.save("new", text: text, files: files) }
    }

    private var current: CatalogModel? { store.catalog.first { $0.name == model } }
    private var canStart: Bool { !busy && !(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty) }

    private func start() async {
        guard canStart else { return }
        // Hand off and go straight into it: more can be added while the PC starts it.
        guard store.startNew(text: text.trimmingCharacters(in: .whitespacesAndNewlines), files: files, model: model, effort: effort, fast: fast && current?.fast == true) else { return }
        text = ""
        files = []
        Drafts.clear("new")
        dismiss()
    }
}

struct Pills: View {
    let options: [String]
    @Binding var selection: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(options, id: \.self) { o in
                    Button(o) { selection = o }
                        .font(.subheadline)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(selection == o ? Theme.accent : Theme.card, in: Capsule())
                        .foregroundStyle(.white)
                }
            }
        }
    }
}

// Like the desktop's model menu: main models, "More models", effort levels with their badges,
// and the Fast mode toggle for models that have it. Read from the server's /api/models.
struct ModelPicker: View {
    let catalog: [CatalogModel]
    @Binding var model: String
    @Binding var effort: String
    @Binding var fast: Bool

    private var main: [CatalogModel] { catalog.filter(\.isMain) }
    private var more: [CatalogModel] { catalog.filter { !$0.isMain } }
    private var current: CatalogModel? { catalog.first { $0.name == model } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Model").font(.subheadline.weight(.semibold))
            if catalog.isEmpty {
                Text("Loading models from your PC…").font(.footnote).foregroundStyle(.secondary)
            } else {
                Pills(options: main.map(\.name) + (more.contains { $0.name == model } ? [model] : []), selection: $model)
                if !more.isEmpty {
                    Menu {
                        ForEach(more) { m in Button(m.name) { model = m.name } }
                    } label: { Label("More models", systemImage: "chevron.down").font(.footnote) }
                }
                if let n = current?.notice { Text(n).font(.caption).foregroundStyle(.secondary) }
                if let efforts = current?.efforts, !efforts.isEmpty {
                    Text("Effort").font(.subheadline.weight(.semibold))
                    Pills(options: efforts.map(\.name), selection: $effort)
                    if let b = efforts.first(where: { $0.name == effort })?.badge {
                        Text(b).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if current?.fast == true {
                    Toggle("Fast mode", isOn: $fast).font(.subheadline.weight(.semibold))
                }
            }
        }
        .onChange(of: model) { _, _ in
            // Keep the effort valid for the new model; fall back to its default.
            guard let m = current, !m.efforts.isEmpty, !m.efforts.contains(where: { $0.name == effort }) else { return }
            effort = m.efforts.first { $0.id == m.defaultEffort }?.name ?? m.efforts[0].name
        }
    }
}
