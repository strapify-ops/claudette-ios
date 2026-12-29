import Foundation
import Security
import UIKit

// MARK: - Models (shapes come from claude-phone server.js)

struct Session: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    var project: String?
    var archived: Bool
    var created: Double?
    var activity: Double?
    var model: String?
    var effort: String?
    var parent: String?
    var kind: String?
    var summary: String?
    var needsAction: String?
    var working: Bool?
    var pending: String?
    var pendingError: String?

    var isWorking: Bool { working ?? false }
    var lastMessageAt: Double?
    // Set when a scheduled task started the session by itself; those get their own tab.
    var scheduled: String?
    var isScheduled: Bool { !(scheduled ?? "").isEmpty }
    // Time of the newest message (server 1.16.1+), else the desktop's last activity.
    var lastActive: Date? { (lastMessageAt ?? activity).map { Date(timeIntervalSince1970: $0 / 1000) } }
}

struct Message: Codable, Hashable {
    let r: String          // user | asst | tool | err | shot
    var t: String?
    var imgs: [String]?
    // Server 1.38+: the message's own number, the same however the window of messages slides, and
    // the shapes of its pictures by key.
    var n: Int?
    var pics: [String: Pic]?
    var ts: String?
    var name: String?
    var short: String?
    var detail: String?
    var files: [SentFile]?
    // r == "ask": the desktop's question card (server 1.24+). answered is set once it has a result.
    var id: String?
    var questions: [AskQuestion]?
    var answered: String?
    // r == "wrap": the desktop's next-step box.
    var recap: String?
    var ask: String?
    var actions: [WrapAction]?
    var done: Bool?

    struct SentFile: Codable, Hashable {
        var k: String; var name: String; var image: Bool
        var w: Double?; var h: Double?; var v: String?
        var size: Int?   // bytes, for files that are not pictures (server 1.41+)
        var pic: Pic { Pic(w: w, h: h, v: v) }
    }
}

// What is known of a picture before the picture itself arrives: its size, and a mark of its content.
struct Pic: Codable, Hashable { var w: Double?; var h: Double?; var v: String? }

struct AskQuestion: Codable, Hashable {
    var question: String
    var header: String?
    var multiSelect: Bool?
    var options: [AskOption]
}
struct AskOption: Codable, Hashable { var label: String; var description: String? }
struct WrapAction: Codable, Hashable { var label: String; var action: String? }

struct QueueItem: Codable, Hashable {
    var text: String?
    var ts: String?
    // Server 1.31+: pictures of a message sent from the phone, and where the message was typed.
    // The desktop app records no text for a waiting message, so one typed on the PC has none.
    var imgs: [String]?
    var pics: [String: Pic]?
    var source: String?
}

struct Detail: Codable {
    var session: Session
    var total: Int
    var messages: [Message]
    var queue: [QueueItem]?
    // Server 1.39+, when a search result was asked for: the number of its message, and how many
    // messages come after the part that was sent.
    var at: Int?
    var newer: Int?
}

struct OkReply: Codable {
    var ok: Bool?
    var error: String?
    var id: String?
    var path: String?
    var queued: Bool?
    var note: String?
}

struct Suggestion: Codable { var text: String? }

// The PC's own check of what works with its Claude desktop app version.
struct HealthReply: Codable { var desktop: String?; var problems: [String]? }

// One row of the desktop's model menu (server /api/models, read from its model catalog).
struct CatalogModel: Codable, Hashable, Identifiable {
    var id: String?
    var name: String
    var section: String?
    var notice: String?
    var efforts: [Effort]
    var defaultEffort: String?
    var fast: Bool?
    var key: String { id ?? name }
    var isMain: Bool { (section ?? "main") == "main" }

    struct Effort: Codable, Hashable { var id: String; var name: String; var badge: String? }
}

// A popup window on the PC (firewall prompt, "are you sure" box) that can block typing into Claude.
struct PCPopup: Codable, Identifiable, Hashable {
    var h: Int64
    var title: String?
    var app: String?
    var front: Bool?
    var secure: Bool?
    var text: String?
    var controls: [Control]
    var id: Int64 { h }
    struct Control: Codable, Hashable { var name: String; var kind: String; var on: Bool? }
}

// MARK: - Keychain

enum Keychain {
    private static let service = "au.com.strapify.claudette"

#if WIDGET
    // The widget reads the app's sign-in but never writes it: a value being replaced is missing for a
    // moment, and the app would take that as signed out. Its own finds last as long as the widget runs.
    private static let lock = NSLock()
    private static var overlay: [String: String] = [:]
    static func get(_ key: String) -> String? {
        lock.lock(); let v = overlay[key]; lock.unlock()
        return v ?? read(key)
    }
    static func set(_ key: String, _ value: String?) { lock.lock(); overlay[key] = value; lock.unlock() }
#else
    static func get(_ key: String) -> String? { read(key) }
#endif

    private static func read(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: key, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

#if !WIDGET
    static func set(_ key: String, _ value: String?) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
        guard let value else { return }
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        // This device only: never restored to another phone or synced to iCloud.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
#endif
}

// Pictures already fetched, kept for a few days so coming back to a session doesn't download them all
// again (iOS empties the memory cache whenever the app is put away). Named by the content mark from
// the PC, so a name always means the same picture.
enum PictureStore {
    private static let dir: URL = {
        let fm = FileManager.default
        let d = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("pictures", isDirectory: true)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        for f in (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let saved = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let saved, saved < Date().addingTimeInterval(-3 * 86400) { try? fm.removeItem(at: f) }
        }
        return d
    }()
    private static func file(_ v: String) -> URL? { !v.isEmpty && v.allSatisfy(\.isHexDigit) ? dir.appendingPathComponent(v) : nil }
    static func get(_ v: String) -> Data? { file(v).flatMap { try? Data(contentsOf: $0) } }
    static func put(_ v: String, _ d: Data) { if let f = file(v) { try? d.write(to: f, options: .atomic) } }
    static func clear() {
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: f) }
    }
}

// MARK: - Client

enum APIError: LocalizedError {
    case server(String), signedOut
    var errorDescription: String? {
        switch self {
        case .server(let s): return s
        case .signedOut: return "Your PC no longer accepts this phone. Pair it again."
        }
    }
}

final class API {
    static let shared = API()

    var baseURL: URL? { Keychain.get("server").flatMap { URL(string: $0) } }
    var token: String? { Keychain.get("token") }
    var isConfigured: Bool { Demo.on || (baseURL != nil && (!(token ?? "").isEmpty || Pairing.isPaired)) }

    let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 60
        c.timeoutIntervalForResource = 60 * 30
        c.httpShouldSetCookies = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        // The delegate accepts only the paired PC's own certificate.
        return URLSession(configuration: c, delegate: PinningDelegate.shared, delegateQueue: nil)
    }()

    func request(_ path: String, method: String = "GET") throws -> URLRequest {
        // Demo mode never touches the network: the address is a placeholder Demo answers itself.
        guard let base = Demo.on ? URL(string: "https://demo.invalid") : baseURL else { throw APIError.signedOut }
        guard let url = URL(string: path, relativeTo: base) else { throw APIError.server("Bad path") }
        var r = URLRequest(url: url)
        r.httpMethod = method
        if Demo.on { return r }
        // A paired phone signs each request with its own key.
        if let id = Keychain.get("deviceId"), let secret = Keychain.get("deviceSecret"), !secret.isEmpty {
            r.setValue("CodeBypass \(id).\(secret)", forHTTPHeaderField: "Authorization")
            return r
        }
        guard let token else { throw APIError.signedOut }
        // The server reads the token from the cp_token cookie (or ?t=, which redirects).
        r.setValue("cp_token=\(token.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? token)", forHTTPHeaderField: "Cookie")
        return r
    }

    private func check(_ data: Data, _ status: Int) throws {
        if status == 401 { throw APIError.signedOut }
        if status >= 400 {
            let e = (try? JSONDecoder().decode(OkReply.self, from: data))?.error
            throw APIError.server(e ?? "Server said \(status)")
        }
    }

    // A request built for one address of the PC, pointed at the address in use now.
    private func rebased(_ req: URLRequest) -> URLRequest {
        guard Pairing.isPaired, let base = baseURL, let u = req.url, u.host != base.host || u.port != base.port,
              var c = URLComponents(url: u, resolvingAgainstBaseURL: true) else { return req }
        c.scheme = base.scheme; c.host = base.host; c.port = base.port
        var r = req
        r.url = c.url
        return r
    }

    private func direct(_ req: URLRequest) async throws -> (Data, Int) {
        let (d, r) = try await session.data(for: rebased(req))
        return (d, (r as? HTTPURLResponse)?.statusCode ?? 0)
    }

    // One request to the PC: straight to it when it answers on the local network (or Tailscale),
    // otherwise sealed end to end and passed through the relay.
    func send(_ req: URLRequest) async throws -> (Data, Int) {
        if Demo.on { return Demo.shared.respond(req) }
        let t = Transport.shared
        if t.route == .relay {
            // Once a minute, see whether the PC is reachable directly again.
            if await t.refresh() == .relay { return try await Relay.perform(req) }
            return try await direct(req)
        }
        do { return try await direct(req) }
        catch let e as URLError where e.code != .cancelled && t.relayReady {
            if await t.refresh(force: true) == .relay { return try await Relay.perform(req) }
            throw e
        }
    }

    func get<T: Decodable>(_ path: String, as: T.Type) async throws -> T {
        let (d, status) = try await send(try request(path))
        try check(d, status)
        return try JSONDecoder().decode(T.self, from: d)
    }

    func post(_ path: String, json: [String: Any] = [:], timeout: TimeInterval = 60) async throws -> OkReply {
        var req = try request(path, method: "POST")
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: json)
        let (d, status) = try await send(req)
        let reply = (try? JSONDecoder().decode(OkReply.self, from: d)) ?? OkReply()
        if status == 401 { throw APIError.signedOut }
        if reply.ok != true { throw APIError.server(reply.error ?? "Server said \(status)") }
        return reply
    }

    func sessions() async throws -> [Session] { try await get("/api/sessions", as: [Session].self) }
    // at: the time of a message to show, wherever it is in the session.
    func detail(_ id: String, at: String? = nil) async throws -> Detail {
        try await get("/api/sessions/\(id)?limit=300" + (at.map { "&at=\(Self.escaped($0))" } ?? ""), as: Detail.self)
    }
    static func escaped(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
    func suggest(_ id: String) async throws -> String { try await get("/api/sessions/\(id)/suggest", as: Suggestion.self).text ?? "" }
    // Long timeout: a reply to an archived session waits on the PC while it is restored.
    func type(_ id: String, _ text: String) async throws { _ = try await post("/api/sessions/\(id)/type", json: ["text": text], timeout: 200) }
    // Answers the desktop's question card. answers: one per question, in order.
    func answer(_ id: String, askID: String, answers: [[String: Any]]) async throws -> OkReply {
        try await post("/api/sessions/\(id)/answer", json: ["id": askID, "answers": answers], timeout: 120)
    }
    func stop(_ id: String) async throws -> OkReply { try await post("/api/sessions/\(id)/stop", timeout: 60) }
#if !WIDGET
    func search(_ q: String) async throws -> SearchReply { try await get("/api/search?q=\(Self.escaped(q))", as: SearchReply.self) }
    func commands(_ session: String?) async throws -> [SlashCommand] {
        try await get("/api/commands" + (session.map { "?session=\($0)" } ?? ""), as: [SlashCommand].self)
    }
#endif
    func models() async throws -> [CatalogModel] { try await get("/api/models", as: [CatalogModel].self) }
    func archive(_ id: String, _ action: String) async throws { _ = try await post("/api/sessions/\(id)/\(action)") }
    // Popups on the PC (server 1.27+): dialogs holding the front, read and pressed from the phone.
    func popups() async throws -> [PCPopup] { try await get("/api/popups", as: [PCPopup].self) }
    func pressPopup(_ h: Int64, _ control: String) async throws { _ = try await post("/api/popups/press", json: ["h": h, "control": control]) }
    func newSession(text: String, model: String, effort: String, fast: Bool) async throws -> String? {
        try await post("/api/new", json: ["text": text, "model": model, "effort": effort, "fast": fast], timeout: 120).id
    }
    func registerPush(_ token: String) async throws {
        _ = try await post("/api/push/apns", json: ["token": token])
    }

    // v: the picture's content mark, when known; one already on the phone is not fetched again.
    func imageData(session id: String, key: String, v: String? = nil) async throws -> Data {
        if let v, let d = PictureStore.get(v) { return d }
        // "i…" keys are transcript images, "f…" keys are files Claude sent with SendUserFile.
        let (d, status) = try await send(try request("/api/sessions/\(id)/\(key.hasPrefix("f") ? "file" : "img")/\(key)" + (v.map { "?v=\($0)" } ?? "")))
        try check(d, status)
        if let v { PictureStore.put(v, d) }
        return d
    }

    // One piece of a sent file (server 1.41+). v: the mark that came with the file, so the PC refuses when
    // the file has changed since.
    func filePiece(session id: String, key: String, v: String, from: Int, len: Int) async throws -> Data {
        var req = try request("/api/sessions/\(id)/file/\(key)?from=\(from)&len=\(len)&v=\(v)")
        req.timeoutInterval = 12
        let (d, status) = try await send(req)
        try check(d, status)
        return d
    }

    // The file on the PC a link in a reply points to (server 1.42+). Small, so a dropped signal is tried again.
    func linkedFile(session id: String, link: String) async throws -> Message.SentFile {
        var req = try request("/api/sessions/\(id)/link?u=\(link.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")")
        req.timeoutInterval = 12
        var drops = 0
        while true {
            do {
                let (d, status) = try await send(req)
                try check(d, status)
                return try JSONDecoder().decode(Message.SentFile.self, from: d)
            } catch let e as URLError {
                drops += 1
                guard drops < 5 else { throw e }
                try await Task.sleep(for: .seconds(drops))
            }
        }
    }

    // Uploads one file and returns the path it landed at on the PC.
    func upload(_ file: Attachment, progress: @escaping (Int64, Int64) -> Void) async throws -> String {
        var req = try request("/api/upload", method: "POST")
        req.setValue(file.name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "file", forHTTPHeaderField: "X-Filename")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let d: Data
        if Demo.on {
            progress(Int64(file.data.count), Int64(file.data.count))
            d = Demo.shared.respond(req).0
        } else if Transport.shared.route == .relay {
            // Away from home: the file goes up in sealed pieces through the relay.
            let (body, status) = try await Relay.upload(name: file.name, data: file.data, progress: progress)
            try check(body, status)
            d = body
        } else {
            let delegate = ProgressDelegate(progress)
            let (body, r) = try await session.upload(for: rebased(req), from: file.data, delegate: delegate)
            try check(body, (r as? HTTPURLResponse)?.statusCode ?? 0)
            d = body
        }
        guard let path = (try? JSONDecoder().decode(OkReply.self, from: d))?.path else { throw APIError.server("\(file.name): no path back") }
        return path
    }
}

private final class ProgressDelegate: NSObject, URLSessionTaskDelegate {
    let cb: (Int64, Int64) -> Void
    init(_ cb: @escaping (Int64, Int64) -> Void) { self.cb = cb }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        cb(totalBytesSent, totalBytesExpectedToSend)
    }
}

// MARK: - Attachments

struct Attachment: Identifiable {
    let id = UUID()
    var name: String
    var data: Data
    var preview: UIImage?

    // Photos go up as JPEG (Claude can't read HEIC), at most 2400 px on the long side.
    static func photo(_ image: UIImage, name: String = "photo") -> Attachment? {
        let k = min(1, 2400 / max(image.size.width, image.size.height))
        let size = CGSize(width: (image.size.width * k).rounded(), height: (image.size.height * k).rounded())
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        let img = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let d = img.jpegData(compressionQuality: 0.88) else { return nil }
        let stamp = Int(Date().timeIntervalSince1970) % 100000
        return Attachment(name: "\(name)-\(stamp).jpg", data: d, preview: img)
    }
}

// The message typed into Claude: the text, then the paths the files landed at on the PC.
func withPaths(_ text: String, _ paths: [String]) -> String {
    guard !paths.isEmpty else { return text }
    let lead = text.isEmpty ? "See the attached file\(paths.count > 1 ? "s" : "")." : text
    return "\(lead)\n\nAttached from my phone:\n" + paths.map { "- " + $0 }.joined(separator: "\n")
}

// Curly and straight quotes count as the same, so a relay that changes one never makes a message show twice.
func normalise(_ s: String) -> String {
    let folded = s.replacingOccurrences(of: "\u{00E2}\u{20AC}\u{2122}", with: "'")
        .replacingOccurrences(of: "\u{2018}", with: "'").replacingOccurrences(of: "\u{2019}", with: "'")
        .replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
    return folded.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
}

// Older phone messages carry "Attached from my phone:" and a list of upload paths. When the
// pictures themselves are shown, the image paths are noise: drop them (and the heading).
func cleanAttachmentLines(_ text: String, hasImages: Bool) -> String {
    guard let r = text.range(of: "Attached from my phone:") else { return text }
    let head = String(text[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    let paths = text[r.upperBound...].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { $0.hasPrefix("- ") }.map { String($0.dropFirst(2)) }
    let isImage = { (p: String) in ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp"].contains((p as NSString).pathExtension.lowercased()) }
    let keep = paths.filter { !(hasImages && isImage($0)) }
    let body = head == "See the attached file." || head == "See the attached files." ? "" : head
    return ([body] + keep).filter { !$0.isEmpty }.joined(separator: "\n")
}
