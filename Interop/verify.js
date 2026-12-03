// The PC's side opens the request the Swift side sealed.  node verify.js vectors.json swift-out.json
const fs = require('fs');
const e2e = require('./e2e');
const v = JSON.parse(fs.readFileSync(process.argv[2], 'utf8')), s = JSON.parse(fs.readFileSync(process.argv[3], 'utf8'));
const { deviceId, sealed } = e2e.splitEnvelope(Buffer.from(s.envelope, 'base64'));
if (deviceId !== v.deviceId) { console.log('FAIL  device id'); process.exit(1); }
const key = e2e.deriveKey(v.pcPriv, v.phonePub, deviceId);
const { header, body } = e2e.unframe(e2e.open(key, sealed, 'req'));
const ok = header.id === 'swiftreq0001' && header.m === 'POST' && header.p === '/api/sessions/local_x/type' && header.ct === 'application/json'
  && header.ts === 1796250000000 && body.toString('base64') === s.body;
console.log(ok ? 'PASS  PC opens the phone\'s sealed request' : 'FAIL  request did not open to the expected content');
process.exit(ok ? 0 : 1);
