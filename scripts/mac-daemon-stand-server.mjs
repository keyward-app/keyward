// The invented Bitwarden server of scripts/mac-daemon-stand.sh: one account, one ssh key with a host.
// Prints its address; ends when its stdin does.
//   node mac-daemon-stand-server.mjs <fixture.json> <private key> <public key>
import * as crypto from 'node:crypto';
import * as fs from 'node:fs';
import http from 'node:http';

const [fixturePath, privatePath, publicPath] = process.argv.slice(2);
const fixture = JSON.parse(fs.readFileSync(fixturePath));
const user = Buffer.from(fixture.user, 'base64');
const seal = value => {
  const iv = crypto.randomBytes(16), c = crypto.createCipheriv('aes-256-cbc', user.subarray(0, 32), iv);
  const ct = Buffer.concat([c.update(value), c.final()]);
  const mac = crypto.createHmac('sha256', user.subarray(32)).update(Buffer.concat([iv, ct])).digest();
  return `2.${iv.toString('base64')}|${ct.toString('base64')}|${mac.toString('base64')}`;
};
const token = () => `e30.${Buffer.from(JSON.stringify({exp: Math.floor(Date.now() / 1000) + 3600})).toString('base64url')}.sig`;
const master = crypto.pbkdf2Sync(fixture.password, fixture.email, fixture.iterations, 32, 'sha256');
const passwordHash = crypto.pbkdf2Sync(master, fixture.password, 1, 32, 'sha256').toString('base64');
const publicKey = fs.readFileSync(publicPath, 'utf8').trim().split(' ').slice(0, 2).join(' ');
const keyFingerprint = 'SHA256:' + crypto.createHash('sha256').update(Buffer.from(publicKey.split(' ')[1], 'base64')).digest('base64').replace(/=+$/, '');
const key = {privateKey: fs.readFileSync(privatePath, 'utf8'), publicKey, keyFingerprint};
const snapshot = {
  profile: {id: 'stand-user', email: fixture.email, key: fixture.protectedKey, privateKey: fixture.protectedPrivateKey, organizations: []},
  folders: [], collections: [], ciphers: [{
    id: 'stand-ssh', type: 5, name: seal('Stand key'), favorite: false, reprompt: 0,
    sshKey: Object.fromEntries(Object.entries(key).map(([k, v]) => [k, seal(v)])),
    fields: [{name: seal('kw-host'), value: seal('stand.example.test'), type: 0}],
  }],
};
const server = http.createServer(async (req, res) => {
  let body = '';
  for await (const b of req) body += b;
  let status = 200, result;
  if (req.url.endsWith('/accounts/prelogin')) result = {kdf: 0, kdfIterations: fixture.iterations};
  else if (req.url.endsWith('/connect/token')) {
    const form = new URLSearchParams(body);
    if (form.get('grant_type') === 'refresh_token') result = {access_token: token(), refresh_token: 'refresh'};
    else if (form.get('password') === passwordHash) result = {access_token: token(), refresh_token: 'refresh', Key: fixture.protectedKey, PrivateKey: fixture.protectedPrivateKey};
    else [status, result] = [400, {error_description: 'invalid_username_or_password'}];
  } else if (req.url.startsWith('/api/sync')) result = snapshot;
  else [status, result] = [404, {}];
  res.writeHead(status, {'content-type': 'application/json'});
  res.end(JSON.stringify(result));
});
server.listen(0, '127.0.0.1', () => console.log(`http://127.0.0.1:${server.address().port}`));
process.stdin.resume().on('end', () => process.exit(0));
