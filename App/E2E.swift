import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

// End-to-end encryption between this phone and the paired PC, used through the relay.
// The PC's half is claude-phone/e2e.js; the two must stay in step (Interop/ checks them in CI).
//
//   shared  = X25519(my private key, their public key)
//   key     = HKDF-SHA256(ikm = shared, salt = "codebypass-e2e-v1", info = device id, 32 bytes)
//   sealed  = nonce (12 random bytes) || ChaCha20-Poly1305 ciphertext || tag (16 bytes)
//   frame   = uint32 big-endian header length || header JSON (UTF-8) || body bytes
//   request : envelope = 1 byte device-id length || device id || sealed(frame, aad = "req")
//   response: sealed(frame, aad = "res:" + request id)
enum E2E {
    struct Malformed: Error {}
    static let salt = Data("codebypass-e2e-v1".utf8)

    static func key(privateKey: Data, pcPublic: Data, deviceId: String) throws -> SymmetricKey {
        let priv = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey)
        let pub = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: pcPublic)
        let shared = try priv.sharedSecretFromKeyAgreement(with: pub)
        return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Data(deviceId.utf8), outputByteCount: 32)
    }

    static func seal(_ key: SymmetricKey, _ plain: Data, aad: String) throws -> Data {
        try ChaChaPoly.seal(plain, using: key, authenticating: Data(aad.utf8)).combined
    }

    static func open(_ key: SymmetricKey, _ sealed: Data, aad: String) throws -> Data {
        try ChaChaPoly.open(try ChaChaPoly.SealedBox(combined: sealed), using: key, authenticating: Data(aad.utf8))
    }

    static func frame(header: [String: Any], body: Data) throws -> Data {
        let h = try JSONSerialization.data(withJSONObject: header)
        var out = Data()
        let n = UInt32(h.count)
        out.append(contentsOf: [UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)])
        out.append(h)
        out.append(body)
        return out
    }

    static func unframe(_ input: Data) throws -> (header: [String: Any], body: Data) {
        let d = [UInt8](input)
        guard d.count >= 4 else { throw Malformed() }
        let n = Int(d[0]) << 24 | Int(d[1]) << 16 | Int(d[2]) << 8 | Int(d[3])
        guard n <= d.count - 4, n <= 65536 else { throw Malformed() }
        guard let header = try JSONSerialization.jsonObject(with: Data(d[4..<(4 + n)])) as? [String: Any] else { throw Malformed() }
        return (header, Data(d[(4 + n)...]))
    }

    static func envelope(_ key: SymmetricKey, deviceId: String, header: [String: Any], body: Data) throws -> Data {
        let id = Data(deviceId.utf8)
        var out = Data([UInt8(id.count)])
        out.append(id)
        out.append(try seal(key, try frame(header: header, body: body), aad: "req"))
        return out
    }
}
