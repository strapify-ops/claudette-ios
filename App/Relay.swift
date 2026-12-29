import Foundation
import CryptoKit
import Security

// Reaching the paired PC from anywhere. At home the phone talks to the PC directly (TLS, pinned
// certificate). Away from home it goes through the relay, with every request and answer sealed
// end to end (E2E.swift), so the relay only passes ciphertext.
enum Route { case direct, relay }

final class Transport {
    static let shared = Transport()
    private let lock = NSLock()
    private var _route: Route = .direct
    private var lastProbe = Date.distantPast

    var route: Route {
        get { lock.lock(); defer { lock.unlock() }; return _route }
        set { lock.lock(); _route = newValue; lock.unlock() }
    }

    var relayReady: Bool {
        Pairing.isPaired && !(Keychain.get("relayToken") ?? "").isEmpty && !(Keychain.get("relayUrl") ?? "").isEmpty
            && !(Keychain.get("relayPcId") ?? "").isEmpty && !(Keychain.get("pcPub") ?? "").isEmpty
    }

    // Is the PC answering directly (same Wi-Fi, or Tailscale)? Quick, and never through the relay.
    func probeDirect(timeout: TimeInterval = 2.5) async -> Bool {
        guard Pairing.isPaired, let current = API.shared.baseURL, let port = current.port,
              let id = Keychain.get("deviceId"), let secret = Keychain.get("deviceSecret") else { return false }
        var hosts = (Keychain.get("hosts") ?? "").split(separator: ",").map(String.init)
        if let h = current.host { hosts.removeAll { $0 == h }; hosts.insert(h, at: 0) }
        let needToken = (Keychain.get("relayToken") ?? "").isEmpty
        return await withTaskGroup(of: (String, Data)?.self) { group in
            for host in hosts {
                group.addTask {
                    guard let url = URL(string: "https://\(host):\(port)/api/pair/me\(needToken ? "?relay=1" : "")") else { return nil }
                    var req = URLRequest(url: url, timeoutInterval: timeout)
                    req.setValue("CodeBypass \(id).\(secret)", forHTTPHeaderField: "Authorization")
                    guard let (data, resp) = try? await API.shared.session.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
                    return (host, data)
                }
            }
            for await hit in group {
                if let (host, data) = hit {
                    group.cancelAll()
                    Keychain.set("server", "https://\(host):\(port)")
                    if let me = try? JSONDecoder().decode(PairReply.self, from: data) { Pairing.saveReach(me) }
                    return true
                }
            }
            return false
        }
    }

    // Picks the route: direct when the PC answers, else the relay. Called when the app comes to the
    // front, when a request fails, and at most once a minute while on the relay.
    @discardableResult
    func refresh(force: Bool = false) async -> Route {
        guard Pairing.isPaired else { route = .direct; return .direct }
        if !force, Date().timeIntervalSince(lastProbe) < 60 { return route }
        lastProbe = Date()
        if await probeDirect() { route = .direct } else if relayReady { route = .relay }
        return route
    }
}

enum Relay {
    static let chunk = 1400 * 1024

    private static func key() throws -> (SymmetricKey, String) {
        guard let id = Keychain.get("deviceId"), let privB64 = Keychain.get("x25519"), let priv = Data(base64Encoded: privB64),
              let pubB64 = Keychain.get("pcPub"), let pub = Data(base64Encoded: pubB64) else { throw APIError.signedOut }
        return (try E2E.key(privateKey: priv, pcPublic: pub, deviceId: id), id)
    }

    // One sealed round trip. Returns the PC's status, content and any "more parts" details.
    private static func roundTrip(method: String, path: String, contentType: String?, fileName: String?, body: Data, timeout: TimeInterval) async throws -> (status: Int, header: [String: Any], body: Data) {
        let s = try sealed(method: method, path: path, contentType: contentType, fileName: fileName, body: body, timeout: timeout)
        var req = s.request
        req.httpBody = s.envelope
        let (data, resp) = try await API.shared.session.data(for: req, delegate: LoadWatch.current)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw APIError.signedOut }
        if status != 200 {
            let e = (try? JSONDecoder().decode(OkReply.self, from: data))?.error
            throw APIError.server(e ?? "The relay said \(status).")
        }
        return try opened(data, id: s.id)
    }

    // A request sealed for the PC, and the answer to it opened, for whoever carries them.
    static func sealed(method: String, path: String, contentType: String?, fileName: String?, body: Data, timeout: TimeInterval) throws -> (request: URLRequest, envelope: Data, id: String) {
        guard let base = Keychain.get("relayUrl"), let pcId = Keychain.get("relayPcId"), let token = Keychain.get("relayToken"),
              let url = URL(string: "\(base)/r/\(pcId)") else { throw APIError.signedOut }
        let (k, deviceId) = try key()
        var idBytes = [UInt8](repeating: 0, count: 12)
        _ = SecRandomCopyBytes(kSecRandomDefault, idBytes.count, &idBytes)
        let reqId = Data(idBytes).base64url
        var header: [String: Any] = ["id": reqId, "ts": Int(Date().timeIntervalSince1970 * 1000), "m": method, "p": path]
        if let contentType { header["ct"] = contentType }
        if let fileName { header["fn"] = fileName }
        var req = URLRequest(url: url, timeoutInterval: max(timeout, 30) + 15)
        req.httpMethod = "POST"
        req.setValue("Device \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        return (req, try E2E.envelope(k, deviceId: deviceId, header: header, body: body), reqId)
    }

    static func opened(_ data: Data, id reqId: String) throws -> (status: Int, header: [String: Any], body: Data) {
        let (k, _) = try key()
        guard !data.isEmpty else { throw APIError.server("Your PC would not open this request. If it keeps happening, unpair and pair again.") }
        let (h, b) = try E2E.unframe(try E2E.open(k, data, aad: "res:" + reqId))
        return ((h["s"] as? Int) ?? 0, h, b)
    }

    // The relay's version of URLSession.data(for:): same request, same kind of answer.
    static func perform(_ req: URLRequest) async throws -> (Data, Int) {
        guard let u = req.url else { throw APIError.server("Bad path") }
        let path = u.path + (u.query.map { "?" + $0 } ?? "")
        let first = try await roundTrip(method: req.httpMethod ?? "GET", path: path, contentType: req.value(forHTTPHeaderField: "Content-Type"),
                                        fileName: req.value(forHTTPHeaderField: "X-Filename"), body: req.httpBody ?? Data(), timeout: req.timeoutInterval)
        var body = first.body
        if let parts = first.header["parts"] as? Int, parts > 1, let pk = first.header["pk"] as? String {
            for i in 1..<parts {
                let more = try await roundTrip(method: "GET", path: "/__part?k=\(pk)&i=\(i)", contentType: nil, fileName: nil, body: Data(), timeout: 60)
                guard more.status == 200 else { throw APIError.server("Part of the answer was lost. Try again.") }
                body.append(more.body)
            }
        }
        return (body, first.status)
    }

    // A file goes up in sealed pieces; the PC puts them together and answers like /api/upload.
    static func upload(name: String, data: Data, progress: @escaping (Int64, Int64) -> Void) async throws -> (Data, Int) {
        var idBytes = [UInt8](repeating: 0, count: 9)
        _ = SecRandomCopyBytes(kSecRandomDefault, idBytes.count, &idBytes)
        let uid = Data(idBytes).base64url
        let n = max(1, Int((Double(data.count) / Double(chunk)).rounded(.up)))
        guard n <= 80 else { throw APIError.server("\(name) is too big to send away from home (limit about 100 MB).") }
        var last: (status: Int, header: [String: Any], body: Data) = (0, [:], Data())
        for i in 0..<n {
            let piece = data.subdata(in: (i * chunk)..<min(data.count, (i + 1) * chunk))
            last = try await roundTrip(method: "POST", path: "/__upload?u=\(uid)&i=\(i)&n=\(n)", contentType: "application/octet-stream", fileName: name, body: piece, timeout: 120)
            guard last.status == 200 else { break }
            progress(Int64(min(data.count, (i + 1) * chunk)), Int64(data.count))
        }
        return (last.body, last.status)
    }
}
