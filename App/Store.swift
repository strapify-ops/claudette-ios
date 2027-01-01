import SwiftUI
import UserNotifications
import WidgetKit

// A message or new session sent from the phone that the PC's own list or transcript hasn't shown yet.
struct Outgoing: Identifiable, Hashable {
    let id: UUID
    var text: String
    var files = 0
    var model: String?        // set for a new session
    var effort: String?
    var state: State = .sending
    var sentText: String?
    var progress: Double = 0
    var note: String?         // where it is right now
    var error: String?
    var at = Date()

    enum State: Hashable { case uploading, sending, sent, failed }
    var isNew: Bool { model != nil }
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
    @Published var pcLogin: PCLogin?               // Claude's own sign-in there, while it needs the owner
    @Published var suggestOff = false              // suggested replies have a sign-in of their own there, and it ended (server 1.48.2+)
    private var lastHealth = Date.distantPast

    // Every few minutes, and every few seconds while Claude is signed out there, so the card goes as soon as he is done.
    func checkHealth(now: Bool = false) async {
        guard now || Date().timeIntervalSince(lastHealth) > (pcLogin?.out == true ? 8 : 300) else { return }
        lastHealth = Date()
        guard let h = try? await API.shared.get("/api/health", as: HealthReply.self) else { return }
        let l = h.login?.ask == true ? h.login : nil
        if l != pcLogin { pcLogin = l }
        let p = (h.problems ?? []).filter { $0 != l?.line }   // the card says that one
        if p != healthProblems { healthProblems = p }
        let off = h.login != nil && h.actions?["suggest"]?.status == "check"
        if off != suggestOff { suggestOff = off }
    }
    @Published var pendingPairLink: String?   // a codebypass://pair link opened from the Camera app
    private var lastHostSearch = Date.distantPast
    // New sessions the PC has not started yet: "new:<id>" is their place until they have an id of their own.
    @Published var started: [String: String] = [:]
    var pendingNew: [Outgoing] { outgoing.values.flatMap { $0 }.filter { $0.isNew && $0.state != .sent }.sorted { $0.at > $1.at } }
    var oldPC = false        // server before 1.45: no outbox there
    var openLatestWhenLoaded = false

    private var poll: Task<Void, Never>?
    private var following: Task<Void, Never>?

    // Something went wrong away from the screen it belongs to. Shown over everything until dismissed.
    @Published var trouble: String?
    func say(_ s: String) { trouble = s }

    init() {
        if let d = UserDefaults.standard.data(forKey: "catalog"), let c = try? JSONDecoder().decode([CatalogModel].self, from: d) { catalog = c }
    }

    // Once, after `shared` exists. Never from init: the outbox asks for Store.shared, and asking for it
    // while it is still being made stops the app at launch (1.29.0 did, with a message left from 1.28).
    private var begun = false
    func begin() {
        guard !begun else { return }
        begun = true
        // Whatever was on its way when the app was closed goes on, or shows why it didn't.
        var jobs = Outbox.shared.load()
        // What an app before 1.29 never heard back about. It may have arrived, so it waits for a tap on Retry.
        var left = Drafts.leftoverInflight().map { (route: $0.0, text: $0.1, files: $0.2, new: nil as OutJob.New?, id: UUID(), done: $0.3) }
        for (id, text, files, meta) in Drafts.leftoverNew() {
            let m = meta.components(separatedBy: "\u{1}")
            left.append((OutJob.newRoute + id.uuidString, text, files, .init(model: m.first ?? "", effort: m.count > 1 ? m[1] : "", fast: m.count > 2 && m[2] == "1"), id, ""))
        }
        for l in left {
            // Every launch of 1.29.0 that stopped here left one more copy behind.
            for j in jobs where j.route == l.route && j.text == l.text { Outbox.shared.forget(j.id) }
            jobs.removeAll { $0.route == l.route && $0.text == l.text }
            do {
                jobs.append(try Outbox.shared.add(l.route, text: l.text, files: l.files, new: l.new, id: l.id, error: "CodeBypass closed before your PC confirmed this. Check that it isn't there already, then Retry."))
                if l.new == nil { Drafts.clearRaw(l.done) } else { Drafts.clearNew(l.id) }
            } catch { say("This phone could not keep an earlier message: \(error.localizedDescription)") }
        }
        for j in jobs where j.doneAt == nil {
            outgoing[j.route, default: []].append(Outgoing(id: j.id, text: j.text, files: j.files.count, model: j.new?.model, effort: j.new?.effort, state: j.error == nil ? .sending : .failed, error: j.error, at: j.at))
        }
    }

    // MARK: sending

    @discardableResult
    private func put(_ route: String, text: String, files: [Attachment], new: OutJob.New? = nil, id: UUID = UUID()) -> UUID? {
        do {
            let j = try Outbox.shared.add(route, text: text, files: files, new: new, id: id)
            outgoing[route, default: []].append(Outgoing(id: j.id, text: text, files: files.count, model: new?.model, effort: new?.effort, state: files.isEmpty ? .sending : .uploading))
            follow()
            return j.id
        } catch {
            say("Not sent. This phone could not save it: \(error.localizedDescription)")
            return nil
        }
    }

    // False when it could not even be kept on the phone; the words then stay in the box.
    @discardableResult
    func send(to id: String, text: String, files: [Attachment]) -> Bool { put(id, text: text, files: files) != nil }

    // Into the new session at once, before the PC has started it: more can be added meanwhile.
    func startNew(text: String, files: [Attachment], model: String, effort: String, fast: Bool) -> Bool {
        let id = UUID(), route = OutJob.newRoute + id.uuidString
        guard put(route, text: text, files: files, new: .init(model: model, effort: effort, fast: fast), id: id) != nil else { return false }
        path = [route]
        return true
    }

    func startedNew(_ j: OutJob, _ sid: String) {
        guard started[j.route] == nil else { return }
        started[j.route] = sid
        let moved = outgoing.removeValue(forKey: j.route) ?? []
        outgoing[sid, default: []].insert(contentsOf: moved, at: 0)
        Task { await loadList() }
    }

    func retry(_ id: UUID) {
        show(id, .sending)
        Outbox.shared.retry(id)
        follow()
    }

    func dismiss(_ id: UUID) {
        for (route, list) in outgoing {
            guard let o = list.first(where: { $0.id == id }) else { continue }
            // What was added to a session that never started goes with it.
            let gone = o.isNew && route.hasPrefix(OutJob.newRoute) ? list.map(\.id) : [id]
            for g in gone { Outbox.shared.drop(g) }
            outgoing[route] = list.filter { !gone.contains($0.id) }
            if o.isNew, path.last == route { path.removeLast() }
        }
    }

    // Back into the New session sheet to change it before sending again.
    func editNew(_ id: UUID) {
        guard let o = pendingNew.first(where: { $0.id == id }) else { return }
        Drafts.save("new", text: o.text, files: Outbox.shared.attachments(id))
        dismiss(id)
        showNew = true
    }

    func show(_ id: UUID, _ state: Outgoing.State, progress: Double = 0, note: String? = nil, error: String? = nil, full: String? = nil) {
        for (route, list) in outgoing {
            guard let i = list.firstIndex(where: { $0.id == id }) else { continue }
            var o = list[i]
            o.state = state; o.progress = progress; o.note = note; o.error = error
            if let full { o.sentText = full }
            if o != list[i] { outgoing[route]![i] = o }
        }
        // Marked sent, then the PC found that it never showed up in the session.
        if state == .failed, !outgoing.values.contains(where: { $0.contains { $0.id == id } }), let j = Outbox.shared.jobs[id] {
            outgoing[j.sid ?? j.route, default: []].append(Outgoing(id: id, text: j.text, files: j.files.count, model: j.new?.model, effort: j.new?.effort, state: .failed, sentText: full, error: error, at: j.at))
        }
    }
    // The signal is the trouble, not the message: it says so and goes on trying.
    func note(_ j: OutJob, _ why: String) {
        for list in outgoing.values { if let o = list.first(where: { $0.id == j.id }) { show(j.id, o.state, progress: o.progress, note: "\(why) Still trying.", full: o.sentText) } }
    }

    // Asks the PC how they are doing while any is on its way.
    func follow() {
        guard following == nil else { return }
        following = Task { [weak self] in
            while !Task.isCancelled, !Outbox.shared.jobs.isEmpty {
                await Outbox.shared.tick()
                try? await Task.sleep(for: .seconds(Outbox.shared.open.isEmpty ? 10 : 1.5))
            }
            self?.following = nil
        }
    }

    func archive(_ id: String, _ action: String) async {
        do { try await API.shared.archive(id, action) }
        catch { say("\(["archive": "Not archived", "unarchive": "Not restored"][action] ?? "Not changed"): \(error is URLError ? LoadWatch.why(error) : error.localizedDescription)") }
        await loadList()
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
        guard path.last.map({ started[$0] ?? $0 }) != id else { return }
        path = [id]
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
        follow()
        if !Demo.on { askForPush() }
    }

    // Back in front: starts again only when it had stopped.
    // He may come straight from signing in on the PC, so that is asked first.
    func resume() {
        if poll == nil { foreground() } else { watch.woke() }
        if configured { Task { await checkHealth(now: true) } }
    }

    func background() {
        poll?.cancel(); poll = nil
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
            if catalog.isEmpty, let c = try? await API.shared.models() { took(c) }
            else if !readCatalog, let c = try? await API.shared.models() { took(c) }
            await checkHealth()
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

    private var readCatalog = false
    private func took(_ c: [CatalogModel]) {
        readCatalog = true; catalog = c
        if let d = try? JSONEncoder().encode(c), !Demo.on { UserDefaults.standard.set(d, forKey: "catalog") }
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
        pcLogin = nil; healthProblems = []; suggestOff = false; lastHealth = .distantPast   // those were that PC's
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
        Outbox.shared.clear(); outgoing = [:]; started = [:]; oldPC = false
        DetailStore.clear()
        PictureStore.clear()
        FileFetch.clear()
        ListStore.clear()
        known = []; listTag = "0"; lastLoad = nil
        poll?.cancel(); poll = nil
        sessions = []
        pcLogin = nil; healthProblems = []; suggestOff = false; lastHealth = .distantPast   // those were that PC's
        path = []
        configured = false
    }

    // MARK: push

    private func askForPush() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
            guard ok else {
                Task { @MainActor in self.pushNote = "Notifications are off, so CodeBypass can't tell you when a message fails. Turn them on in Settings, Notifications, CodeBypass." }
                return
            }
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
                guard tries < 20 else { pushNote = "Your PC could not be told where to send notifications: \(LoadWatch.why(error))"; return }
                try? await Task.sleep(for: .seconds(30))
                return await sendPushToken(hex, tries: tries + 1)
            }
            pushNote = "Push not set up on your PC: \(error.localizedDescription)"
        }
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
        for o in list where !keep.contains(o) { Outbox.shared.forget(o.id) }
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
