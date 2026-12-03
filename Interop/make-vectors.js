// Makes fresh test keys and a PC-sealed answer for the Swift side to open.  node make-vectors.js > vectors.json
const e2e = require('./e2e');
const pc = e2e.newKeyPair(), phone = e2e.newKeyPair();
const deviceId = 'd_0123456789ab', requestId = 'nodereq00001';
const key = e2e.deriveKey(pc.priv, phone.pub, deviceId);
const responseBody = JSON.stringify({ ok: true, note: 'sealed by the PC ✓' });
console.log(JSON.stringify({
  deviceId, requestId, responseBody,
  pcPriv: pc.priv, pcPub: pc.pub, phonePub: phone.pub,
  phonePrivRaw: Buffer.from(phone.priv, 'base64').subarray(-32).toString('base64'),
  keyHex: key.toString('hex'),
  pcResponse: e2e.seal(key, e2e.frame({ s: 200, ct: 'application/json' }, Buffer.from(responseBody)), 'res:' + requestId).toString('base64'),
}));
