// End-to-end encryption between a paired phone and this PC (used through the relay).
// The same scheme is implemented in the iPhone app (App/E2E.swift); keep the two in step.
//
//   shared  = X25519(my private key, their public key)
//   key     = HKDF-SHA256(ikm = shared, salt = "codebypass-e2e-v1", info = device id, 32 bytes)
//   sealed  = nonce (12 random bytes) || ChaCha20-Poly1305 ciphertext || tag (16 bytes)
//   frame   = uint32 big-endian header length || header JSON (UTF-8) || body bytes
//   request : envelope = 1 byte device-id length || device id || sealed(frame, aad = "req")
//             header = { id, ts, m (method), p (path and query), ct (content type), fn (file name) }
//   response: sealed(frame, aad = "res:" + request id); header = { s (status), ct, parts, pk }
const crypto = require('crypto');

const SALT = Buffer.from('codebypass-e2e-v1');
const SPKI_X25519 = Buffer.from('302a300506032b656e032100', 'hex');

function newKeyPair() {
  const { publicKey, privateKey } = crypto.generateKeyPairSync('x25519');
  return {
    priv: privateKey.export({ type: 'pkcs8', format: 'der' }).toString('base64'),
    pub: publicKey.export({ type: 'spki', format: 'der' }).subarray(-32).toString('base64'),
  };
}

function deriveKey(myPrivB64, theirPubB64, deviceId) {
  const privateKey = crypto.createPrivateKey({ key: Buffer.from(myPrivB64, 'base64'), format: 'der', type: 'pkcs8' });
  const raw = Buffer.from(theirPubB64, 'base64');
  if (raw.length !== 32) throw new Error('bad public key');
  const publicKey = crypto.createPublicKey({ key: Buffer.concat([SPKI_X25519, raw]), format: 'der', type: 'spki' });
  const shared = crypto.diffieHellman({ privateKey, publicKey });
  return Buffer.from(crypto.hkdfSync('sha256', shared, SALT, Buffer.from(deviceId), 32));
}

function seal(key, plain, aad) {
  const nonce = crypto.randomBytes(12);
  const c = crypto.createCipheriv('chacha20-poly1305', key, nonce, { authTagLength: 16 });
  c.setAAD(Buffer.from(aad));
  const ct = Buffer.concat([c.update(plain), c.final()]);
  return Buffer.concat([nonce, ct, c.getAuthTag()]);
}

function open(key, sealed, aad) {
  if (sealed.length < 28) throw new Error('short');
  const d = crypto.createDecipheriv('chacha20-poly1305', key, sealed.subarray(0, 12), { authTagLength: 16 });
  d.setAAD(Buffer.from(aad));
  d.setAuthTag(sealed.subarray(sealed.length - 16));
  return Buffer.concat([d.update(sealed.subarray(12, sealed.length - 16)), d.final()]);
}

function frame(header, body) {
  const h = Buffer.from(JSON.stringify(header));
  const len = Buffer.alloc(4);
  len.writeUInt32BE(h.length);
  return Buffer.concat([len, h, body || Buffer.alloc(0)]);
}

function unframe(buf) {
  const n = buf.readUInt32BE(0);
  if (n > buf.length - 4 || n > 65536) throw new Error('bad frame');
  return { header: JSON.parse(buf.subarray(4, 4 + n).toString('utf8')), body: buf.subarray(4 + n) };
}

// Phone side of the wire format (used by the test client; the app has its own in Swift).
function sealRequest(key, deviceId, header, body) {
  const id = Buffer.from(deviceId);
  return Buffer.concat([Buffer.from([id.length]), id, seal(key, frame(header, body), 'req')]);
}
function splitEnvelope(buf) {
  const n = buf[0];
  if (!n || n > 40 || buf.length < 1 + n + 28) throw new Error('bad envelope');
  return { deviceId: buf.subarray(1, 1 + n).toString('utf8'), sealed: buf.subarray(1 + n) };
}

module.exports = { newKeyPair, deriveKey, seal, open, frame, unframe, sealRequest, splitEnvelope };
