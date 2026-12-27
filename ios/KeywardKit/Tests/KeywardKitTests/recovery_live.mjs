/**
 * Runs RecoveryLiveTests against a real keyward-server:
 *   node --import <server repo>/scripts/libsodium-alias.mjs recovery_live.mjs <server repo> <http://host:port>
 *
 * Every account is reached through a proxy that spoils the first answer of /recovery/finish.
 */
import { spawn } from "node:child_process";
import { createServer } from "node:http";
import { dirname } from "node:path";
import { fileURLToPath } from "node:url";

const [repo, target] = process.argv.slice(2);
const {
  buildRegisterMaterial, deriveLoginAuthHash, encryptItemData, DEFAULT_KDF_PARAMS: kdf, fromBase64,
} = await import(`${repo}/web/packages/crypto/dist/index.js`);

async function post(path, body, token) {
  const res = await fetch(`${target}/api/v1${path}`, {
    method: "POST", body: JSON.stringify(body),
    headers: { "content-type": "application/json", ...(token ? { authorization: `Bearer ${token}` } : {}) },
  });
  if (!res.ok) throw new Error(`${path}: ${res.status} ${await res.text()}`);
  return res.json();
}

async function account() {
  const email = `ios-${crypto.randomUUID()}@example.com`, password = `old-${crypto.randomUUID()}`;
  const { fields, secrets } = await buildRegisterMaterial({ password, kdfParams: kdf, orgName: "Personal", vaultName: "Default" });
  await post("/register", { ...fields, email, kdf: { type: kdf.kdf_type, memory: kdf.kdf_memory, iters: kdf.kdf_iters, parallel: kdf.kdf_parallel } });
  const { authHash } = await deriveLoginAuthHash(password, fromBase64(fields.kdf_salt), kdf);
  const { access_token } = await post("/login", { email, auth_hash: authHash, device_id: crypto.randomUUID() });
  const item = crypto.randomUUID(), value = `secret-${crypto.randomUUID()}`;
  await post("/items", {
    vault_id: fields.vault_id, item_id: item, item_type: "login", key_version: 1,
    data_enc: await encryptItemData(secrets.vaultKey, { name: "Item", password: value }, { vaultId: fields.vault_id, itemId: item, itemType: "login" }),
  }, access_token);
  return { email, password, item, value };
}

/** `spoil(res, forward)` answers the first finish; everything else goes through. */
async function proxy(spoil) {
  let spoilt = false;
  const server = createServer(async (req, res) => {
    const chunks = [];
    for await (const c of req) chunks.push(c);
    const forward = async () => {
      const { host, connection, "content-length": _, ...headers } = req.headers;
      const answer = await fetch(target + req.url, { method: req.method, headers, body: chunks.length ? Buffer.concat(chunks) : undefined });
      return [answer.status, Buffer.from(await answer.arrayBuffer())];
    };
    if (spoil && !spoilt && req.url.endsWith("/recovery/finish")) {
      spoilt = true;
      return spoil(res, forward);
    }
    const [status, body] = await forward();
    res.writeHead(status, { "content-type": "application/json" }).end(body);
  });
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  return `http://127.0.0.1:${server.address().port}`;
}

const page = (res, status) => res.writeHead(status, { "content-type": "text/html" }).end("<h1>proxy</h1>");
const ways = {
  "answer arrives": null,
  "saved, connection cut": async (res, forward) => { await forward(); res.destroy(); },
  "saved, 502 from a proxy": async (res, forward) => { await forward(); page(res, 502); },
  "saved, 200 with a page of a proxy": async (res, forward) => { await forward(); page(res, 200); },
  "spare": null,
};
const cases = [];
for (const [name, spoil] of Object.entries(ways)) cases.push({ name, server: await proxy(spoil), ...(await account()) });

const test = spawn("swift", ["test", "--filter", "RecoveryLiveTests"], {
  cwd: dirname(fileURLToPath(import.meta.url)), stdio: "inherit", env: { ...process.env, KW_RECOVERY_LIVE: JSON.stringify(cases) },
});
test.on("exit", (code) => process.exit(code ?? 1));
