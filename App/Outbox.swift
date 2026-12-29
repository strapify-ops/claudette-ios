import UIKit
import UserNotifications

// Everything on its way to the PC. A message or a new session is written to disk, then handed to iOS
// itself (a background URL session), which finishes the job with the app closed. The PC (server 1.45+)
// takes it once under its id, types it in, and sends a push when that fails. If the message never leaves
// the phone, a reminder set beforehand goes off, even when the app was swiped away.
struct OutJob: Codable {
    struct File: Codable { var name: String; var size: Int }
    struct New: Codable { var model: String; var effort: String; var fast: Bool }
    var id: UUID
    var route: String         // the session's id, or "new:<id of the new session's job>"
    var text: String
    var files: [File]
    var new: New?
    var prev: UUID?           // the one sent just before it to the same place
    var at = Date()
    var go = 0                // a higher one starts a failed message over on the PC
    var handed = false        // the PC has it
    var sid: String?
    var error: String?
    var doneAt: Date?

    static let newRoute = "new:"
    var name: String { id.uuidString }
    var bytes: Int { files.reduce(0) { $0 + $1.size } }
    var body: [String: Any] {
        var b: [String: Any] = ["id": name, "text": text, "try": go, "files": files.map { ["name": $0.name, "size": $0.size] as [String: Any] }]
        if let new { b["new"] = ["model": new.model, "effort": new.effort, "fast": new.fast] }
        else if route.hasPrefix(Self.newRoute) { b["after"] = String(route.dropFirst(Self.newRoute.count)) }
        else { b["to"] = route }
        if let prev { b["prev"] = prev.uuidString }
        return b
    }
}

// What the PC says about one of them.
struct OutView: Codable {
    var id: String?; var state: String?; var error: String?; var sid: String?; var full: String?
    var got: [[Int]]?         // pieces of each file that have arrived
}

@MainActor
final class Outbox: NSObject {
    static let shared = Outbox()
    static let sessionID = "au.com.strapify.claudette.outbox"
    static let piece = 1400 * 1024      // what one sealed envelope can carry; a dropped signal costs one piece
    var finished: (() -> Void)?         // iOS woke the app for finished transfers and waits for this

    private(set) var jobs: [UUID: OutJob] = [:]
    private var tasks: [String: URLSessionTask] = [:]     // "<id>|m" the message, "<id>|<file>|<piece>|<pieces>"
    private var heard: [Int: Data] = [:]
    private var sent: [String: Int64] = [:]               // bytes on their way per piece
    private var arrived: [UUID: Set<String>] = [:]
    private var moved: [UUID: Date] = [:]
    private var trouble: [UUID: (at: Date, why: String)] = [:]    // a piece that did not get through
    private var handing: Set<UUID> = []
    private var ready = false, ticking = false
    private var store: Store { Store.shared }

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        c.isDiscretionary = false
        c.sessionSendsLaunchEvents = true
        c.httpShouldSetCookies = false
        c.timeoutIntervalForResource = 24 * 3600
        return URLSession(configuration: c, delegate: self, delegateQueue: .main)
    }()

    // MARK: on disk

    private static let root: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("outbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    private func dir(_ id: UUID) -> URL { Self.root.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func save(_ j: OutJob) {
        jobs[j.id] = j
        do { try JSONEncoder().encode(j).write(to: dir(j.id).appendingPathComponent("job.json"), options: .atomic) }
        catch { store.say("This phone could not save a message: \(error.localizedDescription)") }
    }
    private func change(_ id: UUID, _ f: (inout OutJob) -> Void) {
        guard var j = jobs[id] else { return }
        f(&j); save(j)
    }
    func attachments(_ id: UUID) -> [Attachment] {
        (jobs[id]?.files ?? []).enumerated().compactMap { i, f in
            (try? Data(contentsOf: dir(id).appendingPathComponent("f\(i)"))).map { Attachment(name: f.name, data: $0, preview: UIImage(data: $0)) }
        }
    }

    // What was on its way when the app was last closed.
    func load() -> [OutJob] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Self.root.path)) ?? []
        for n in names {
            guard let id = UUID(uuidString: n), let d = try? Data(contentsOf: dir(id).appendingPathComponent("job.json")),
                  let j = try? JSONDecoder().decode(OutJob.self, from: d) else { continue }
            if (j.doneAt ?? j.at) < Date().addingTimeInterval(j.doneAt != nil ? -600 : -6 * 86400) { try? FileManager.default.removeItem(at: dir(id)); continue }
            jobs[id] = j
        }
        session.getAllTasks { all in
            Task { @MainActor in
                for t in all { if let k = t.taskDescription, self.id(k).map({ self.jobs[$0] != nil }) == true { self.tasks[self.key(k)] = t } else { t.cancel() } }
                self.ready = true
                for j in self.jobs.values.sorted(by: { $0.at < $1.at }) where j.error == nil && !j.handed { self.hand(j.id) }
            }
        }
        return jobs.values.sorted { $0.at < $1.at }
    }

    // MARK: sending

    // Throws when the phone itself can't keep it (a full disk): nothing was sent then.
    func add(_ route: String, text: String, files: [Attachment], new: OutJob.New? = nil, id: UUID = UUID(), error: String? = nil) throws -> OutJob {
        let before = jobs.values.filter { $0.route == route && $0.doneAt == nil && $0.error == nil }.max { $0.at < $1.at }
        var j = OutJob(id: id, route: route, text: text, files: files.map { .init(name: $0.name, size: $0.data.count) }, new: new, prev: before?.id)
        j.error = error     // kept, but it waits for Retry
        try FileManager.default.createDirectory(at: dir(id), withIntermediateDirectories: true)
        for (i, f) in files.enumerated() { try f.data.write(to: dir(id).appendingPathComponent("f\(i)"), options: .atomic) }
        try JSONEncoder().encode(j).write(to: dir(id).appendingPathComponent("job.json"), options: .atomic)
        jobs[id] = j
        if error == nil { go(j) }
        return j
    }

    func retry(_ id: UUID) {
        change(id) { $0.go += 1; $0.handed = false; $0.error = nil; $0.doneAt = nil; $0.at = Date() }
        arrived[id] = nil
        if let j = jobs[id] { go(j) }
    }

    private func go(_ j: OutJob) {
        remind(j)
        if !Demo.on && !store.oldPC { queueMessage(j); queuePieces(j, have: []) }
        hand(j.id)
    }

    // Shown in the session, so there is nothing left to follow.
    func forget(_ id: UUID) {
        for (k, t) in tasks where self.id(k) == id { t.cancel(); tasks[k] = nil }
        jobs[id] = nil; arrived[id] = nil; moved[id] = nil; trouble[id] = nil
        calm(id)
        try? FileManager.default.removeItem(at: dir(id))
    }
    func drop(_ id: UUID) {
        let told = jobs[id] != nil && !Demo.on
        forget(id)
        if told { Task { if var r = try? API.shared.request("/api/outbox/\(id.uuidString)", method: "DELETE") { r.timeoutInterval = 15; _ = try? await API.shared.send(r) } } }
    }
    func clear() { for id in jobs.keys { forget(id) } }

    // The quick way, while the app is awake (iOS gives about 30 s after it is closed): straight to the
    // PC, by whichever route works. The copy handed to iOS stays as the safety net until the PC has it.
    private func hand(_ id: UUID) {
        guard !handing.contains(id), let first = jobs[id], !first.handed, first.error == nil else { return }
        handing.insert(id)
        var bg = UIBackgroundTaskIdentifier.invalid
        bg = UIApplication.shared.beginBackgroundTask(withName: "send") { UIApplication.shared.endBackgroundTask(bg); bg = .invalid }
        Task {
            defer { handing.remove(id); if bg != .invalid { UIApplication.shared.endBackgroundTask(bg) } }
            var wait = 1.0, odd = 0
            while let j = jobs[id], !j.handed, j.error == nil {
                if Demo.on || store.oldPC { return await oldWay(j) }
                do {
                    var req = try API.shared.request("/api/outbox", method: "POST")
                    req.timeoutInterval = 12
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.httpBody = try JSONSerialization.data(withJSONObject: j.body)
                    let (d, status) = try await API.shared.send(req)
                    if answered(id, status, d) { return }
                    odd += 1
                    if odd >= 5 { return failed(id, Self.reason(d, status), tell: true) }
                } catch APIError.signedOut { return failed(id, APIError.signedOut.localizedDescription, tell: true) }
                catch { store.note(j, LoadWatch.why(error)) }
                try? await Task.sleep(for: .seconds(wait))
                wait = min(wait * 2, 10)
            }
        }
    }

    // The PC's answer to the message itself, from either way. False: worth another try.
    @discardableResult private func answered(_ id: UUID, _ status: Int, _ d: Data) -> Bool {
        guard let j = jobs[id], j.error == nil else { return true }
        if status == 200, let v = try? JSONDecoder().decode(OutView.self, from: d), v.state != nil {
            if !j.handed { change(id) { $0.handed = true } }
            tasks.removeValue(forKey: "\(id.uuidString)|m")?.cancel()
            apply(v, id)
            store.follow()
            return true
        }
        if status == 404 { store.oldPC = true; return false }      // a PC from before 1.45: sent the old way
        if (400..<500).contains(status) { failed(id, Self.reason(d, status), tell: true); return true }
        return false
    }
    private static func reason(_ d: Data, _ status: Int) -> String { (try? JSONDecoder().decode(OkReply.self, from: d))?.error ?? "Your PC answered with error \(status)." }

    private func failed(_ id: UUID, _ why: String, tell: Bool) {
        guard let j = jobs[id] else { return }
        change(id) { $0.error = why }
        for (k, t) in tasks where self.id(k) == id { t.cancel(); tasks[k] = nil }
        calm(id)
        store.show(id, .failed, error: why)
        if tell && UIApplication.shared.applicationState != .active { notify(j, title: j.new == nil ? "Not sent" : "New session did not start", why, in: nil) }
    }

    // A PC without the outbox, and the demo: uploads, then the message, with the app open.
    private func oldWay(_ j: OutJob) async {
        do {
            let paths = try await store.uploadAll(attachments(j.id)) { f in self.store.show(j.id, .uploading, progress: f, note: "Keep CodeBypass open.") }
            store.show(j.id, .sending, note: j.new == nil ? "Keep CodeBypass open." : "Starting on your PC. Keep CodeBypass open.")
            let full = withPaths(j.text, paths)
            var v = OutView(state: "sent", full: full)
            if let n = j.new { v.sid = try await API.shared.newSession(text: full, model: n.model, effort: n.effort, fast: n.fast) }
            else {
                var to = j.route
                while to.hasPrefix(OutJob.newRoute) {     // written before its session existed
                    if let real = store.started[to] { to = real } else if jobs[j.id] == nil { return } else { try await Task.sleep(for: .seconds(1)) }
                }
                try await API.shared.type(to, full); v.sid = to
            }
            change(j.id) { $0.handed = true }
            apply(v, j.id)
        } catch { failed(j.id, error.localizedDescription, tell: true); await store.checkPopups() }
    }

    // MARK: how they are doing

    var open: [OutJob] { jobs.values.filter { $0.error == nil && $0.doneAt == nil } }

    // While the app is open: asks the PC about all of them, and sends again whatever did not arrive.
    func tick() async {
        guard ready, !ticking, !Demo.on, !store.oldPC else { return }
        // A sent one is followed a little longer: the PC checks that it really showed up.
        let ask = jobs.values.filter { $0.handed }
        for j in ask where j.doneAt.map({ $0 < Date().addingTimeInterval(-300) }) == true { forget(j.id) }
        for j in jobs.values where !j.handed && j.error == nil { hand(j.id) }
        guard !ask.isEmpty else { return }
        ticking = true; defer { ticking = false }
        struct Reply: Decodable { var jobs: [OutView] }
        do {
            let r = try await API.shared.get("/api/outbox?ids=" + ask.map(\.name).joined(separator: ","), as: Reply.self, timeout: 10)
            let known = Dictionary(r.jobs.map { ($0.id ?? "", $0) }, uniquingKeysWith: { a, _ in a })
            for j in ask {
                if let v = known[j.name] { apply(v, j.id) }
                else if j.doneAt == nil && j.error == nil { change(j.id) { $0.handed = false }; hand(j.id) }   // the PC lost it
            }
        } catch { for j in ask where j.doneAt == nil && j.error == nil { store.note(j, LoadWatch.why(error)) } }
    }

    private func apply(_ v: OutView, _ id: UUID) {
        guard let j = jobs[id] else { return }
        if let sid = v.sid, j.sid != sid { change(id) { $0.sid = sid }; if j.new != nil { store.startedNew(j, sid) } }
        switch v.state {
        case "files":
            let got = Set((v.got ?? []).enumerated().flatMap { f, ps in ps.map { "\(f)|\($0)" } })
            arrived[id] = got
            if let m = moved[id], Date().timeIntervalSince(m) > 30 {      // stuck: by whichever route works now
                for (k, t) in tasks where self.id(k) == id { t.cancel(); tasks[k] = nil }
            }
            // After a failed piece a short rest, and the reason on the screen, in place of trying nonstop.
            let t = trouble[id].flatMap { Date().timeIntervalSince($0.at) < 8 ? $0 : nil }
            if t == nil { queuePieces(j, have: got) }
            store.show(id, .uploading, progress: part(j), note: t.map { "\($0.why) Still trying." })
        case "queued", "sending":
            calm(id)
            store.show(id, .sending, note: v.error ?? (j.new != nil ? "Starting on your PC…" : j.route.hasPrefix(OutJob.newRoute) ? "On your PC. Goes in once the session has started." : "On your PC, being typed in…"), full: v.full)
        case "sent":
            calm(id)
            if j.doneAt == nil { change(id) { $0.doneAt = Date(); $0.error = nil } }
            store.show(id, .sent, full: v.full)
        case "failed":
            if j.error == nil { failed(id, v.error ?? "Your PC did not say why.", tell: false) }    // the PC sent the push
        default: break
        }
    }

    private func part(_ j: OutJob) -> Double {
        var n: Int64 = 0
        for (i, f) in j.files.enumerated() {
            for p in 0..<Self.pieces(f.size) { n += (arrived[j.id] ?? []).contains("\(i)|\(p)") ? Int64(min(Self.piece, f.size - p * Self.piece)) : sent["\(j.name)|\(i)|\(p)"] ?? 0 }
        }
        return min(1, Double(n) / Double(max(1, j.bytes)))
    }

    // MARK: handing over to iOS

    static func pieces(_ size: Int) -> Int { max(1, (size + piece - 1) / piece) }
    private func id(_ k: String) -> UUID? { UUID(uuidString: String(k.prefix(36))) }
    private func key(_ k: String) -> String { k.split(separator: "|").prefix(k.contains("|m") ? 2 : 3).joined(separator: "|") }

    private func queueMessage(_ j: OutJob) {
        guard let d = try? JSONSerialization.data(withJSONObject: j.body) else { return }
        queue("\(j.name)|m", path: "/api/outbox", type: "application/json", body: d)
    }

    private func queuePieces(_ j: OutJob, have: Set<String>) {
        for (i, f) in j.files.enumerated() {
            let n = Self.pieces(f.size)
            let want = (0..<n).filter { !have.contains("\(i)|\($0)") && tasks["\(j.name)|\(i)|\($0)"] == nil }
            guard !want.isEmpty else { continue }
            guard let h = try? FileHandle(forReadingFrom: dir(j.id).appendingPathComponent("f\(i)")) else {
                return failed(j.id, "\(f.name) is no longer on this phone. Attach it again.", tell: true)
            }
            defer { try? h.close() }
            for p in want {
                guard (try? h.seek(toOffset: UInt64(p * Self.piece))) != nil, let d = try? h.read(upToCount: Self.piece) else {
                    return failed(j.id, "\(f.name) could not be read on this phone. Attach it again.", tell: true)
                }
                queue("\(j.name)|\(i)|\(p)", path: "/api/outbox/\(j.name)/\(i)/\(p)/\(n)", type: "application/octet-stream", body: d)
            }
            moved[j.id] = Date()
        }
    }

    private func queue(_ k: String, path: String, type: String, body: Data) {
        guard let id = id(k), tasks[k] == nil else { return }
        let file = dir(id).appendingPathComponent("up-" + k.dropFirst(37).replacingOccurrences(of: "|", with: "-"))
        do {
            var req: URLRequest, data = body, mark = ""
            if Transport.shared.route == .relay {
                let s = try Relay.sealed(method: "POST", path: path, contentType: type, fileName: nil, body: body, timeout: 120)
                (req, data) = (s.request, s.envelope); mark = "|" + s.id
            } else {
                req = try API.shared.request(path, method: "POST")
                req.setValue(type, forHTTPHeaderField: "Content-Type")
                req.timeoutInterval = 120
            }
            req.httpBody = nil
            try data.write(to: file, options: .atomic)
            let t = session.uploadTask(with: req, fromFile: file)
            t.taskDescription = k + mark
            tasks[k] = t
            t.resume()
        } catch { store.say("This phone could not prepare a message: \(error.localizedDescription)") }
    }

    private func ended(_ t: URLSessionTask, _ error: Error?) {
        let d = heard.removeValue(forKey: t.taskIdentifier) ?? Data()
        guard let desc = t.taskDescription, let id = id(desc) else { return }
        let k = key(desc)
        guard tasks[k] == nil || tasks[k] === t else { return }       // replaced by a newer one
        tasks[k] = nil; sent[k] = nil
        guard jobs[id] != nil, (error as? URLError)?.code != .cancelled else { return }
        var status = (t.response as? HTTPURLResponse)?.statusCode ?? 0, body = d
        let sealed = desc.dropFirst(k.count + 1)
        if error == nil, !sealed.isEmpty {
            if status == 200, let r = try? Relay.opened(d, id: String(sealed)) { (status, body) = (r.status, r.body) } else { status = 0 }
        }
        if k.hasSuffix("|m") {
            if status != 0, answered(id, status, body) { return }
            hand(id)
        } else if status == 200 {
            arrived[id, default: []].insert(k.dropFirst(37).description)
            moved[id] = Date(); trouble[id] = nil
            if let j = jobs[id] {
                if j.files.enumerated().allSatisfy({ i, f in (0..<Self.pieces(f.size)).allSatisfy { arrived[id]!.contains("\(i)|\($0)") } }) && j.handed { calm(id) }
                store.show(id, .uploading, progress: part(j))
            }
        } else {    // tick() asks the PC which pieces it has, and sends the rest again
            trouble[id] = (Date(), error.map(LoadWatch.why) ?? (status == 0 ? "The relay could not reach your PC." : Self.reason(body, status)))
        }
    }

    // MARK: reminders

    // Set before anything else, taken away once the PC has everything. iOS shows it even when the app was
    // swiped away, which also stops the transfers.
    private func remind(_ j: OutJob) {
        notify(j, title: j.new == nil ? "Your message may not have been sent" : "Your new session may not have started",
               "It is still on this phone. Open CodeBypass and it goes out by itself.", in: 150 + Double(j.bytes) / 40_000)
    }
    private func calm(_ id: UUID) { UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["out-" + id.uuidString]) }
    private func notify(_ j: OutJob, title: String, _ body: String, in secs: Double?) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body + (j.text.isEmpty ? "" : " Message: \"\(j.text.prefix(90))\"")
        c.sound = .default
        c.userInfo = ["job": j.name, "sid": j.sid ?? j.route]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "out-" + j.name, content: c, trigger: secs.map { UNTimeIntervalNotificationTrigger(timeInterval: $0, repeats: false) }))
    }
}

extension Outbox: URLSessionDataDelegate {
    nonisolated func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        PinningDelegate.shared.urlSession(session, didReceive: challenge, completionHandler: completionHandler)
    }
    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        MainActor.assumeIsolated { heard[dataTask.taskIdentifier, default: Data()].append(data) }
    }
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        MainActor.assumeIsolated {
            guard let desc = task.taskDescription, let id = id(desc), let j = jobs[id], !key(desc).hasSuffix("|m") else { return }
            sent[key(desc)] = totalBytesSent
            moved[id] = Date()
            store.show(id, .uploading, progress: part(j))
        }
    }
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated { ended(task, error) }
    }
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated { finished?(); finished = nil }
    }
}

// The last look of each session, so it opens at once and the PC only has to say what is new.
enum DetailStore {
    private static let dir: URL = {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    private static let queue = DispatchQueue(label: "session-details")
    private static func file(_ id: String) -> URL { dir.appendingPathComponent(id.replacingOccurrences(of: "/", with: "_") + ".json") }

    static func load(_ id: String) -> Detail? { (try? Data(contentsOf: file(id))).flatMap { try? JSONDecoder().decode(Detail.self, from: $0) } }
    static func save(_ d: Detail) {
        guard d.tag != nil, (d.newer ?? 0) == 0, !Demo.on else { return }
        queue.async {
            guard let b = try? JSONEncoder().encode(d) else { return }
            try? b.write(to: file(d.session.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            // The 60 opened last are plenty.
            let all = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            guard all.count > 60 else { return }
            let when = { (u: URL) in (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
            for u in all.sorted(by: { when($0) > when($1) }).dropFirst(60) { try? FileManager.default.removeItem(at: u) }
        }
    }
    static func clear() {
        queue.async { for u in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: u) } }
    }
    // A push just came in for this session: have it ready before the tap.
    static func fetch(_ id: String) async {
        guard let d = try? await API.shared.detail(id, have: load(id)?.tag ?? "") else { return }
        save(d)
    }
}
