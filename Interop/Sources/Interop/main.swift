import Foundation
import Crypto

// usage: Interop <vectors.json from make-vectors.js> <swift-out.json to write>
func fail(_ why: String) -> Never { print("FAIL  " + why); exit(1) }
let args = CommandLine.arguments
guard args.count == 3, let raw = FileManager.default.contents(atPath: args[1]),
      let v = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { fail("cannot read vectors") }
func b64(_ k: String) -> Data { Data(base64Encoded: v[k] as! String)! }
let deviceId = v["deviceId"] as! String

// 1. Both sides derive the same key.
let key = try E2E.key(privateKey: b64("phonePrivRaw"), pcPublic: b64("pcPub"), deviceId: deviceId)
let keyHex = key.withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
guard keyHex == v["keyHex"] as! String else { fail("derived key differs from the PC's") }
print("PASS  same key on both sides")

// 2. The phone opens an answer the PC sealed.
let (h, body) = try E2E.unframe(try E2E.open(key, b64("pcResponse"), aad: "res:" + (v["requestId"] as! String)))
guard h["s"] as? Int == 200, h["ct"] as? String == "application/json", String(decoding: body, as: UTF8.self) == v["responseBody"] as! String else { fail("PC answer did not open to the expected content") }
print("PASS  phone opens the PC's sealed answer")

// 3. A tampered answer must not open.
var bad = b64("pcResponse"); bad[bad.count - 3] ^= 1
if (try? E2E.open(key, bad, aad: "res:" + (v["requestId"] as! String))) != nil { fail("a tampered answer opened") }
print("PASS  tampered answer refused")

// 4. The phone seals a request for the PC to open (checked by verify.js).
let reqBody = Data("{\"text\":\"hello from swift \u{1F44B}\"}".utf8)
let env = try E2E.envelope(key, deviceId: deviceId, header: ["id": "swiftreq0001", "ts": 1796250000000, "m": "POST", "p": "/api/sessions/local_x/type", "ct": "application/json"], body: reqBody)
let out: [String: Any] = ["envelope": env.base64EncodedString(), "body": reqBody.base64EncodedString()]
try JSONSerialization.data(withJSONObject: out).write(to: URL(fileURLWithPath: args[2]))
print("PASS  request sealed for the PC")
