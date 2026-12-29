import SwiftUI
import UserNotifications
import WidgetKit

// A message sent from the phone that the transcript hasn't shown yet.
struct Outgoing: Identifiable, Hashable {
    let id = UUID()
    var text: String
    var sentText: String?
    var state: State
    var progress: Double = 0
    var error: String?
    var at = Date()

    enum State: Hashable { case uploading, sending, sent, failed }
}

// A new session sent from the phone: in the list at once, red if the PC never started it.
struct PendingNew: Identifiable, Hashable {
    let id: UUID
    var text: String
    var model: String
    var effort: String
    var fast: Bool
    var phase = "Sending…"
    var failed = false
    var error: String?
    var at = Date()
}

@MainActor
final class Store: ObservableObject {
    static let shared = Store()
    @Published var popups: [PCPopup] = []
    @Published var popupNote: String?

    // Looks for popups on the PC: after a failed send/start, on pull-to-refresh, or from the menu.
    func checkPopups(say: Bool = false) async {
        do {
            popups = try await API.shared.popups()
            popupNote = say && popups.isEmpty ? "No popups open on your PC." : nil
        } catch {
            if say { popupNote = "Couldn't read PC popups: \(error.localizedDescription)" }
        }
    }

    func press(_ p: PCPopup, _ c: PCPopup.Control) async {
        do {
            try await API.shared.pressPopup(p.h, c.name)
            popupNote = nil
        } catch {
            popupNote = "Couldn't press \(c.name): \(error.localizedDescription)"
        }
        try? await Task.sleep(nanoseconds: 700_000_000)
        await checkPopups()
    }

    @Published var configured = API.shared.isConfigured
    @Published var sessions: [Session] = []
    @Published var listError: String?
    let watch = LoadWatch()              // how the list is coming along
    private var known: [Session] = []    // the list as the PC last sent it, and its tag
    private var listTag = "0"
    @Published var path: [String] = []
    @Published var outgoing: [String: [Outgoing]] = [:]
    @Published var pushNote: String?
    @Published var lastLoad: Date?
    @Published var catalog: [CatalogModel] = []
    @Published var showNew = false
    @Published var healthProblems: [String] = []   // what the PC says is not working right now (server 1.30+)
    private var lastHealth = Date.distantPast
    @Published var pendingPairLink: String?   // a codebypass://pair link opened from the Camera app
    private var lastHostSearch = Date.distantPast
    @Published var pendingNew: [PendingNew] = []
    private var pendingFiles: [UUID: [Attachment]] = [:]
    var openLatestWhenLoaded = false
    private var retryFiles: [UUID: [Attachment]] = [:]

    private var poll: Task<Void, Never>?

    init() {
        // Sends the app never heard back about (killed or put away mid-send) come back as failed, ready to retry.
        for (sid, text, files, dirName) in Drafts.leftoverInflight() {
            var o = Outgoing(text: text, state: .failed)
            o.error = "CodeBypass closed before your PC confirmed this. Retry to send it."
            outgoing[sid, default: []].append(o)
            retryFiles[o.id] = files
            Drafts.clearRaw(dirName)
            Drafts.saveInflight(o.id, session: sid, text: text, files: files)
        }
        // New sessions the app never heard back about come back red, ready to retry.
        for (id, text, files, meta) in Drafts.leftoverNew() {
            let m = meta.components(separatedBy: "\u{1}")
            var p = PendingNew(id: id, text: text, model: m.first ?? "", effort: m.count > 1 ? m[1] : "", fast: m.count > 2 && m[2] == "1")
            p.failed = true
            p.error = "CodeBypass closed before your PC confirmed this. Check the list in case it started, else Retry."
            pendingNew.append(p)
            pendingFiles[id] = files
        }
    }

    // MARK: new sessions

    func startNew(text: String, files: [Attachment], model: String, effort: String, fast: Bool) {
        let p = PendingNew(id: UUID(), text: text, model: model, effort: effort, fast: fast)
        pendingNew.insert(p, at: 0)
        pendingFiles[p.id] = files
        Drafts.saveNew(p.id, text: text, files: files, meta: [model, effort, fast ? "1" : "0"].joined(separator: "\u{1}"))
        runNew(p.id)
    }

    func retryNew(_ id: UUID) {
        updateNew(id) { $0.failed = false; $0.error = nil; $0.phase = "Sending…"; $0.at = Date() }
        runNew(id)
    }

    func dismissNew(_ id: UUID) {
        pendingNew.removeAll { $0.id == id }
        pendingFiles[id] = nil
        Drafts.clearNew(id)
    }

    // Back into the New session sheet to change it before sending again.
    func editNew(_ id: UUID) {
        guard let p = pendingNew.first(where: { $0.id == id }) else { return }
        Drafts.save("new", text: p.text, files: pendingFiles[id] ?? [])
        dismissNew(id)
        showNew = true
    }

    private func updateNew(_ id: UUID, _ f: (inout PendingNew) -> Void) {
        guard let i = pendingNew.firstIndex(where: { $0.id == id }) else { return }
        f(&pendingNew[i])
    }

    private func runNew(_ id: UUID) {
        guard let p = pendingNew.first(where: { $0.id == id }) else { return }
        let files = pendingFiles[id] ?? []
        let bg = UIApplication.shared.beginBackgroundTask(withName: "new") {}
        Task {
            defer { UIApplication.shared.endBackgroundTask(bg) }
            do {
                var paths: [String] = []
                if !files.isEmpty {
                    updateNew(id) { $0.phase = "Uploading 0%. Keep CodeBypass open." }
                    paths = try await uploadAll(files) { f in self.updateNew(id) { $0.phase = "Uploading \(Int(f * 100))%. Keep CodeBypass open." } }
                }
                updateNew(id) { $0.phase = "Sent. Starting on your PC…" }
                let sid = try await API.shared.newSession(text: withPaths(p.text, paths), model: p.model, effort: p.effort, fast: p.fast)
                await loadList()
                dismissNew(id)
                if let sid, path.isEmpty { open(sid) }
            } catch {
                updateNew(id) { $0.failed = true; $0.error = error.localizedDescription }
                await checkPopups()
            }
        }
    }

    func session(_ id: String) -> Session? { sessions.first { $0.id == id } }

    // A search result: the session opens at the found words, marked.
    struct Jump { var ts: String; var found: Found }
    var jumps: [String: Jump] = [:]
    func open(_ hit: SearchHit) {
        if let ts = hit.ts { jumps[hit.id] = Jump(ts: ts, found: hit.target) }
        open(hit.id)
    }

    func open(_ id: String) {
        if path.last != id { path = [id] }
    }

    // A link to another session in a reply, written [its title](#local_<id>), which iOS can't open by itself.
    // It opens on top of this one, so Back returns to where the link was; false for any other link.
    func follow(_ url: URL) -> Bool {
        guard url.scheme == nil, url.path.isEmpty, let id = url.fragment, id.hasPrefix("local_") else { return false }
        if let i = path.lastIndex(of: id) { path = Array(path[...i]) } else { path.append(id) }
        return true
    }

    func foreground() {
        guard configured else { return }
        poll?.cancel(); poll = nil
        // The list as it was last time, until the PC answers: on a weak signal that can take a while.
        watch.woke()
        if sessions.isEmpty && !Demo.on {
            (listTag, known) = ListStore.load()
            sessions = known.map { var s = $0; s.working = false; return s }   // "working" was true then, not now
        }
        poll = Task { [weak self] in
            // Home Wi-Fi or away? Decide before the first request so it doesn't wait on a dead address.
            await Transport.shared.refresh(force: true)
            while !Task.isCancelled {
                await self?.loadList()
                try? await Task.sleep(for: .seconds(self?.lastLoad == nil ? 1 : 5))
            }
        }
        if !Demo.on { askForPush() }
    }

    // Back in front: starts again only when it had stopped.
    func resume() { if poll == nil { foreground() } else { watch.woke() } }

    func background() {
        poll?.cancel(); poll = nil
        poll = nil
        // Replies sent just now should leave the widget too.
        WidgetCenter.shared.reloadAllTimelines()
    }

    func loadList() async {
        do {
            let had = listTag
            let c = try await watch.run { try await API.shared.sessions(have: had) }
            guard had == listTag else { return }   // another load was quicker
            if let all = c.all { known = all } else {
                var new = Dictionary((c.changed ?? []).map { ($0.id, $0) }, uniquingKeysWith: { $1 })
                let gone = Set(c.gone ?? [])
                known = known.filter { !gone.contains($0.id) }.map { new.removeValue(forKey: $0.id) ?? $0 }
                known += (c.changed ?? []).filter { new[$0.id] != nil }
            }
            listTag = c.tag ?? "0"
            sessions = known
            listError = nil
            lastLoad = Date()
            if !Demo.on { SpotlightIndex.update(sessions); ListStore.save(known, tag: listTag) }
            if openLatestWhenLoaded, let latest = sessions.filter({ !$0.archived }).max(by: { ($0.lastMessageAt ?? $0.activity ?? 0) < ($1.lastMessageAt ?? $1.activity ?? 0) }) {
                openLatestWhenLoaded = false
                open(latest.id)
            }
            if catalog.isEmpty, let c = try? await API.shared.models() { catalog = c }
            // Every few minutes: has a desktop update or the publisher switched anything off?
            if Date().timeIntervalSince(lastHealth) > 300 {
                lastHealth = Date()
                if let h = try? await API.shared.get("/api/health", as: HealthReply.self) { healthProblems = h.problems ?? [] }
            }
        } catch APIError.signedOut {
            // "Remove this phone" on the PC: back to the pairing screen.
            if Pairing.isPaired { signOut(tellPC: false); return }
            listError = APIError.signedOut.localizedDescription
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            listError = error is URLError ? nil : error.localizedDescription   // a bad signal: the note at the top says so
            // Away from home Wi-Fi the PC may answer on another of its addresses.
            if Pairing.isPaired, Date().timeIntervalSince(lastHostSearch) > 15 {
                lastHostSearch = Date()
                let was = Transport.shared.route
                let now = await Transport.shared.refresh(force: true)
                if now == .relay || was == .relay { await loadList() }
            }
        }
    }

    func signIn(server: String, token: String) {
        var s = server.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.contains("://") { s = "http://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        Keychain.set("server", s)
        Keychain.set("token", token.trimmingCharacters(in: .whitespacesAndNewlines))
        configured = API.shared.isConfigured
        foreground()
    }

    // Sample sessions with no PC: every screen works, nothing leaves the phone.
    func startDemo() {
        Demo.on = true
        pushNote = "Demo: these are sample sessions and nothing is sent anywhere. Leave the demo from the menu at the top."
        configured = true
        foreground()
    }

    func leaveDemo() {
        Demo.on = false
        poll?.cancel(); poll = nil
        pushNote = nil
        sessions = []
        path = []
        configured = API.shared.isConfigured
        if configured { foreground() }
    }

    func paired() {
        configured = API.shared.isConfigured
        listError = nil
        foreground()
    }

    func signOut(tellPC: Bool = true) {
        if Pairing.isPaired {
            // Ask the PC to forget this phone's key too.
            if tellPC, let req = try? API.shared.request("/api/pair/me", method: "DELETE") {
                Task.detached { _ = try? await API.shared.session.data(for: req) }
            }
            Pairing.forget()
        }
        Keychain.set("token", nil)
        PictureStore.clear()
        FileFetch.clear()
        ListStore.clear()
        known = []; listTag = "0"; lastLoad = nil
        poll?.cancel(); poll = nil
        sessions = []
        path = []
        configured = false
    }

    // MARK: push

    private func askForPush() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
            guard ok else { return }
            DispatchQueue.main.async { UIApplication.shared.registerForRemoteNotifications() }
        }
    }

    func sendPushToken(_ hex: String, tries: Int = 0) async {
        do {
            try await API.shared.registerPush(hex)
            pushNote = nil
        } catch {
            // A dropped signal says nothing about push: try again a little later.
            if error is URLError {
                guard tries < 20 else { return }
                try? await Task.sleep(for: .seconds(30))
                return await sendPushToken(hex, tries: tries + 1)
            }
            pushNote = "Push not set up on your PC: \(error.localizedDescription)"
        }
    }

    // MARK: sending

    func send(to id: String, text: String, files: [Attachment]) {
        let item = Outgoing(text: text, state: files.isEmpty ? .sending : .uploading)
        outgoing[id, default: []].append(item)
        run(id, item.id, text: text, files: files)
    }

    // Try a failed message again: files already on the PC are not uploaded twice.
    func retry(_ id: String, _ itemID: UUID) {
        guard let o = outgoing[id]?.first(where: { $0.id == itemID }) else { return }
        update(id, itemID) { $0.state = o.sentText == nil && !(retryFiles[itemID] ?? []).isEmpty ? .uploading : .sending; $0.error = nil; $0.progress = 0 }
        if let full = o.sentText { run(id, itemID, text: full, files: [], already: true) }
        else { run(id, itemID, text: o.text, files: retryFiles[itemID] ?? []) }
    }

    private func run(_ id: String, _ itemID: UUID, text: String, files: [Attachment], already: Bool = false) {
        retryFiles[itemID] = files
        Drafts.saveInflight(itemID, session: id, text: text, files: files)
        // Keep running for a while if the app is put away mid-upload.
        let bg = UIApplication.shared.beginBackgroundTask(withName: "send") {}
        Task {
            defer { UIApplication.shared.endBackgroundTask(bg) }
            do {
                let paths = try await uploadAll(files) { frac in self.update(id, itemID) { $0.progress = frac } }
                let full = already ? text : withPaths(text, paths)
                update(id, itemID) { $0.state = .sending; $0.sentText = full }
                try await API.shared.type(id, full)
                update(id, itemID) { $0.state = .sent; $0.at = Date() }
                retryFiles[itemID] = nil
                Drafts.clearInflight(itemID)
            } catch {
                update(id, itemID) { $0.state = .failed; $0.error = error.localizedDescription }
                await checkPopups()
            }
        }
    }

    func update(_ id: String, _ itemID: UUID, _ f: (inout Outgoing) -> Void) {
        guard var list = outgoing[id], let i = list.firstIndex(where: { $0.id == itemID }) else { return }
        f(&list[i])
        outgoing[id] = list
    }

    func dismiss(_ id: String, _ itemID: UUID) {
        outgoing[id]?.removeAll { $0.id == itemID }
        retryFiles[itemID] = nil
        Drafts.clearInflight(itemID)
    }

    // Sent messages leave once their text shows in the transcript (or after 10 minutes).
    func reconcile(_ id: String, with messages: [Message]) {
        guard let list = outgoing[id], !list.isEmpty else { return }
        let users = Set(messages.suffix(60).filter { $0.r == "user" }.map { normalise($0.t ?? "") })
        let keep = list.filter { o in
            guard o.state == .sent else { return true }
            if Date().timeIntervalSince(o.at) > 600 { return false }
            // The PC pastes images as pictures and drops the "Attached from my phone" heading, so match the plain text too.
            let plain = normalise(cleanAttachmentLines(o.sentText ?? o.text, hasImages: true))
            return !(users.contains(normalise(o.sentText ?? o.text)) || users.contains(plain) || (!o.text.isEmpty && users.contains { $0.hasPrefix(normalise(o.text)) }))
        }
        if keep.count != list.count { outgoing[id] = keep }
    }

    func uploadAll(_ files: [Attachment], report: @escaping @MainActor (Double) -> Void) async throws -> [String] {
        guard !files.isEmpty else { return [] }
        let tally = Tally(files.map { Int64(max(1, $0.data.count)) })
        return try await withThrowingTaskGroup(of: (Int, String).self) { group in
            for (i, f) in files.enumerated() {
                group.addTask {
                    let p = try await API.shared.upload(f) { s, t in
                        let frac = tally.set(i, s, t)
                        Task { @MainActor in report(frac) }
                    }
                    return (i, p)
                }
            }
            var out = Array(repeating: "", count: files.count)
            for try await (i, p) in group { out[i] = p }
            return out
        }
    }
}

final class Tally: @unchecked Sendable {
    private var sent: [Int64]
    private var total: [Int64]
    private let lock = NSLock()
    init(_ total: [Int64]) { self.total = total; sent = total.map { _ in 0 } }
    func set(_ i: Int, _ s: Int64, _ t: Int64) -> Double {
        lock.lock(); defer { lock.unlock() }
        sent[i] = s
        if t > 0 { total[i] = t }
        return Double(sent.reduce(0, +)) / Double(max(1, total.reduce(0, +)))
    }
}

// The session list on disk, so the app opens with the last one instead of an empty page.
// Written at most every 30 seconds, off the main thread; removed on sign-out.
enum ListStore {
    private static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("sessions.json")   // not Caches: iOS may empty that
    private static let queue = DispatchQueue(label: "sessions-list")
    private static var savedAt = Date.distantPast

    static func load() -> (String, [Session]) {
        guard let d = try? Data(contentsOf: file), let c = try? JSONDecoder().decode(ListChange.self, from: d), let all = c.all else { return ("0", []) }
        return (c.tag ?? "0", all)
    }
    static func save(_ list: [Session], tag: String) {
        guard Date().timeIntervalSince(savedAt) > 30 else { return }
        savedAt = Date()
        queue.async { if let d = try? JSONEncoder().encode(ListChange(tag: tag, all: list)) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) } }
    }
    static func clear() {
        savedAt = .distantPast
        queue.async { try? FileManager.default.removeItem(at: file) }
    }
}
