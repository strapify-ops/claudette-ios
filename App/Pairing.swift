import SwiftUI
#if !WIDGET
import VisionKit
#endif
import CryptoKit

// Pairing with the PC (public release plan, Phase 1).
// The PC shows a QR code: codebypass://pair?h=<addresses>&p=<port>&c=<one-time code>&f=<certificate
// fingerprint>&n=<PC name>. The phone trades the code for its own key, kept in the Keychain on this
// device only, and from then on talks to the PC over TLS, accepting only that certificate.

extension Data {
    var base64url: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

struct PairLink {
    var hosts: [String]
    var port: Int
    var code: String
    var pin: String?      // certificate fingerprint; nil when the code was typed by hand
    var pcName: String?

    static func parse(_ text: String) -> PairLink? {
        guard let c = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              c.scheme == "codebypass", c.host == "pair" else { return nil }
        let q = Dictionary((c.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        let hosts = (q["h"] ?? "").split(separator: ",").map(String.init).filter { !$0.isEmpty }
        guard !hosts.isEmpty, let code = q["c"], !code.isEmpty, let pin = q["f"], !pin.isEmpty else { return nil }
        return PairLink(hosts: hosts, port: Int(q["p"] ?? "") ?? 8788, code: code, pin: pin, pcName: q["n"])
    }
}

// Accepts only the PC's own certificate. While a typed code is being used there is no fingerprint
// yet, so the certificate seen is remembered and the person compares its check number with the PC.
final class PinningDelegate: NSObject, URLSessionDelegate {
    static let shared = PinningDelegate()
    private let lock = NSLock()
    private var cached: String?
    private var loaded = false
    var pending: String?          // fingerprint from a scanned code, during pairing
    var learning = false          // typed code: accept, and note what was seen
    private(set) var seen: String?

    var pin: String? {
        lock.lock(); defer { lock.unlock() }
        if !loaded { cached = Keychain.get("certPin"); loaded = true }
        return cached
    }
    func reload() { lock.lock(); loaded = false; relayLoaded = false; lock.unlock() }
    private var relayLoaded = false
    private var cachedRelayHost: String?
    var relayHost: String? {
        lock.lock(); defer { lock.unlock() }
        if !relayLoaded { cachedRelayHost = Keychain.get("relayUrl").flatMap { URL(string: $0)?.host }; relayLoaded = true }
        return cachedRelayHost
    }
    func forgetSeen() { seen = nil }

    static func fingerprint(_ trust: SecTrust) -> Data? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else { return nil }
        return Data(SHA256.hash(data: SecCertificateCopyData(leaf) as Data))
    }
    // The six digits the PC's pairing page shows as "Security check".
    static func checkDigits(_ fingerprint: String) -> String {
        var s = fingerprint.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let d = Data(base64Encoded: s), d.count >= 4 else { return "" }
        let n = (UInt32(d[0]) << 24 | UInt32(d[1]) << 16 | UInt32(d[2]) << 8 | UInt32(d[3])) % 1_000_000
        return String(format: "%06d", n)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else { return completionHandler(.performDefaultHandling, nil) }
        // The relay is an ordinary public site with an ordinary certificate: no pin there.
        if pending == nil, !learning, challenge.protectionSpace.host == relayHost { return completionHandler(.performDefaultHandling, nil) }
        let want = pending ?? pin
        guard let fp = Self.fingerprint(trust)?.base64url else { return completionHandler(.cancelAuthenticationChallenge, nil) }
        if learning && pending == nil {
            seen = fp
            return completionHandler(.useCredential, URLCredential(trust: trust))
        }
        guard let want, !want.isEmpty else { return completionHandler(.performDefaultHandling, nil) }
        completionHandler(fp == want ? .useCredential : .cancelAuthenticationChallenge, fp == want ? URLCredential(trust: trust) : nil)
    }
}

struct PairReply: Codable {
    var ok: Bool?; var id: String?; var secret: String?; var pc: String?; var error: String?
    // How to reach the PC: its current addresses, its encryption key and the relay (server 1.29+).
    var addresses: [String]?; var pcPub: String?; var relay: RelayInfo?
    struct RelayInfo: Codable { var url: String?; var pcId: String?; var token: String? }
}

enum Pairing {
    struct Result { var server: String; var id: String; var secret: String; var pin: String; var hosts: [String]; var port: Int; var pc: String; var reply: PairReply }

    static var isPaired: Bool { !(Keychain.get("deviceSecret") ?? "").isEmpty }

    // This phone's X25519 key pair; the public half goes to the PC now so the Phase 2 relay
    // can encrypt end to end without pairing again.
    static func publicKey() -> String {
        if let saved = Keychain.get("x25519"), let d = Data(base64Encoded: saved), let k = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: d) {
            return k.publicKey.rawRepresentation.base64EncodedString()
        }
        let k = Curve25519.KeyAgreement.PrivateKey()
        Keychain.set("x25519", k.rawRepresentation.base64EncodedString())
        return k.publicKey.rawRepresentation.base64EncodedString()
    }

    // Tries each of the PC's addresses in turn. Nothing is saved here: see save().
    static func pair(_ link: PairLink) async throws -> Result {
        let d = PinningDelegate.shared
        d.pending = link.pin
        d.learning = link.pin == nil
        d.forgetSeen()
        let phoneName = await UIDevice.current.name
        defer { d.pending = nil; d.learning = false }
        var last: Error = APIError.server("Could not reach your PC. Check the phone is on the same Wi-Fi.")
        for host in link.hosts {
            guard let url = URL(string: "https://\(host):\(link.port)/api/pair") else { continue }
            var req = URLRequest(url: url, timeoutInterval: 5)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: ["code": link.code, "name": phoneName, "pub": publicKey()])
            do {
                let (data, _) = try await API.shared.session.data(for: req)
                let r = try JSONDecoder().decode(PairReply.self, from: data)
                guard r.ok == true, let id = r.id, let secret = r.secret else { throw APIError.server(r.error ?? "The PC refused the code.") }
                guard let pin = link.pin ?? d.seen else { throw APIError.server("The PC's certificate could not be read.") }
                return Result(server: "https://\(host):\(link.port)", id: id, secret: secret, pin: pin, hosts: link.hosts, port: link.port, pc: r.pc ?? link.pcName ?? "your PC", reply: r)
            } catch let e as APIError { throw e }  // the PC answered: no point trying its other addresses
            catch { last = (error as? URLError)?.code == .cancelled ? APIError.server("That is not the PC this code came from.") : last }
        }
        throw last
    }

    static func save(_ r: Result) {
        Keychain.set("token", nil)
        Keychain.set("server", r.server)
        Keychain.set("deviceId", r.id)
        Keychain.set("deviceSecret", r.secret)
        Keychain.set("certPin", r.pin)
        Keychain.set("hosts", r.hosts.joined(separator: ","))
        Keychain.set("pcName", r.pc)
        Demo.on = false
        saveReach(r.reply)
        PinningDelegate.shared.reload()
        Transport.shared.route = .direct
    }

    // Keeps what the PC says about reaching it: addresses for home, key and relay for away.
    static func saveReach(_ r: PairReply) {
        if let a = r.addresses, !a.isEmpty {
            let old = (Keychain.get("hosts") ?? "").split(separator: ",").map(String.init)
            let all = a + old.filter { !a.contains($0) }
            if all != old { Keychain.set("hosts", all.prefix(8).joined(separator: ",")); PinningDelegate.shared.reload() }
        }
        if let k = r.pcPub, !k.isEmpty, Keychain.get("pcPub") != k { Keychain.set("pcPub", k) }
        if let u = r.relay?.url, let p = r.relay?.pcId {
            if Keychain.get("relayUrl") != u { Keychain.set("relayUrl", u); PinningDelegate.shared.reload() }
            if Keychain.get("relayPcId") != p { Keychain.set("relayPcId", p) }
            if let t = r.relay?.token, !t.isEmpty { Keychain.set("relayToken", t) }
        }
    }

    // Tells the PC to forget a key (best effort), without it being saved here.
    static func discard(_ r: Result) async {
        guard let url = URL(string: r.server + "/api/pair/me") else { return }
        let d = PinningDelegate.shared
        d.pending = r.pin
        defer { d.pending = nil }
        var req = URLRequest(url: url, timeoutInterval: 5)
        req.httpMethod = "DELETE"
        req.setValue("CodeBypass \(r.id).\(r.secret)", forHTTPHeaderField: "Authorization")
        _ = try? await API.shared.session.data(for: req)
    }

    static func forget() {
        for k in ["deviceId", "deviceSecret", "certPin", "hosts", "pcName", "pcPub", "relayUrl", "relayPcId", "relayToken"] { Keychain.set(k, nil) }
        Transport.shared.route = .direct
        PinningDelegate.shared.reload()
    }

    // The PC may be reachable on another of its addresses (home Wi-Fi vs Tailscale).
    static func findPC() async -> Bool {
        guard isPaired, let hosts = Keychain.get("hosts")?.split(separator: ",").map(String.init), hosts.count > 1,
              let current = API.shared.baseURL, let port = current.port,
              let id = Keychain.get("deviceId"), let secret = Keychain.get("deviceSecret") else { return false }
        for host in hosts where host != current.host {
            guard let url = URL(string: "https://\(host):\(port)/api/pair/me") else { continue }
            var req = URLRequest(url: url, timeoutInterval: 3)
            req.setValue("CodeBypass \(id).\(secret)", forHTTPHeaderField: "Authorization")
            if let (_, resp) = try? await API.shared.session.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 {
                Keychain.set("server", "https://\(host):\(port)")
                return true
            }
        }
        return false
    }
}

// MARK: - Screens (the app only: the widget shares the code above)
#if !WIDGET

struct PairView: View {
    @EnvironmentObject var store: Store
    @State private var scanning = false
    @State private var typing = false
    @State private var busy = false
    @State private var error: String?
    @State private var address = ""
    @State private var code = ""
    @State private var toConfirm: Pairing.Result?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Pair with your PC").font(.title2.bold())
            Text("On your PC, open CodeBypass from the icon near the clock and choose Pair a phone. Then scan the code it shows. Your phone and PC need to be on the same Wi-Fi.")
                .foregroundStyle(.secondary)
            Button {
                error = nil
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable { scanning = true }
                else { error = "The camera can't be used for scanning. Allow camera access in Settings, or type the code instead."; typing = true }
            } label: {
                Label(busy ? "Pairing…" : "Scan the code", systemImage: "qrcode.viewfinder").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent).disabled(busy)

            DisclosureGroup("Type the code instead", isExpanded: $typing) {
                VStack(spacing: 10) {
                    TextField("PC address, e.g. 192.168.1.20", text: $address)
                        .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .padding(10).background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                    TextField("Code, e.g. ABCD-EFGH", text: $code)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled().font(.body.monospaced())
                        .padding(10).background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                    Button("Pair") {
                        let host = address.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
                        let parts = host.split(separator: ":")
                        start(PairLink(hosts: [String(parts.first ?? "")], port: parts.count > 1 ? Int(parts[1]) ?? 8788 : 8788, code: code, pin: nil, pcName: nil))
                    }
                    .buttonStyle(.bordered).disabled(busy || address.isEmpty || code.count < 8)
                }.padding(.top, 8)
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        }
        .sheet(isPresented: $scanning) {
            ScannerSheet { text in
                scanning = false
                if let link = PairLink.parse(text) { start(link) } else { error = "That isn't a CodeBypass pairing code." }
            }
        }
        .alert("Check the number on your PC", isPresented: Binding(get: { toConfirm != nil }, set: { if !$0 { toConfirm = nil } })) {
            Button("It matches") { if let r = toConfirm { finish(r) } }
            Button("It's different", role: .destructive) {
                if let r = toConfirm { Task { await Pairing.discard(r) } }
                error = "Pairing cancelled. Something between your phone and PC changed the connection. Try again on your home Wi-Fi."
            }
        } message: {
            Text("Your PC's pairing page shows a Security check number. Only continue if it is \(Self.spaced(PinningDelegate.checkDigits(toConfirm?.pin ?? ""))).")
        }
        .onChange(of: store.pendingPairLink) { _, text in
            guard let text, let link = PairLink.parse(text) else { return }
            store.pendingPairLink = nil
            start(link)
        }
        .onAppear {
            if let text = store.pendingPairLink, let link = PairLink.parse(text) { store.pendingPairLink = nil; start(link) }
        }
    }

    static func spaced(_ s: String) -> String { s.count == 6 ? String(s.prefix(3)) + " " + String(s.suffix(3)) : s }

    private func start(_ link: PairLink) {
        busy = true; error = nil
        Task {
            defer { busy = false }
            do {
                let r = try await Pairing.pair(link)
                if link.pin == nil { toConfirm = r } else { finish(r) }  // a typed code needs the by-eye check
            } catch { self.error = error.localizedDescription }
        }
    }

    private func finish(_ r: Pairing.Result) {
        Pairing.save(r)
        store.paired()
    }
}

struct ScannerSheet: View {
    let found: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            QRScanner(found: found).ignoresSafeArea(edges: .bottom)
                .navigationTitle("Scan the code on your PC").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let c = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                          recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false, isHighlightingEnabled: true)
        c.delegate = context.coordinator
        try? c.startScanning()
        return c
    }
    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) { vc.stopScanning() }
    func makeCoordinator() -> Coordinator { Coordinator(found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        private var done = false
        init(_ found: @escaping (String) -> Void) { self.found = found }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in addedItems {
                if case .barcode(let b) = item, let s = b.payloadStringValue, s.hasPrefix("codebypass://") {
                    done = true
                    found(s)
                    return
                }
            }
        }
    }
}
#endif
