#!/usr/bin/env python3
"""Expected values of the sealed link, worked out from crates/ui/src/link.rs without the Swift code.

    python3 link_vectors.py > ../Fixtures/link.json      # needs `pip install cryptography`

HKDF is written out by hand after RFC 5869, so that only the curve and AES-GCM are a library's.
The keys are made up for this file and used nowhere else.
"""
import base64, hashlib, hmac, json, struct
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

SALT = b"keyward terminal v1"
page_secret = hashlib.sha256(b"keyward test vector: page").digest()
plugin_secret = hashlib.sha256(b"keyward test vector: plugin").digest()


def key_pair(secret):
    k = ec.derive_private_key(int.from_bytes(secret, "big"), ec.SECP256R1())
    return k, k.public_key().public_bytes(Encoding.X962, PublicFormat.UncompressedPoint)


def hkdf(ikm, salt, info, length=32):
    prk = hmac.new(salt, ikm, hashlib.sha256).digest()
    out, block, n = b"", b"", 1
    while len(out) < length:
        block = hmac.new(prk, block + info + bytes([n]), hashlib.sha256).digest()
        out, n = out + block, n + 1
    return out[:length]


b64 = lambda b: base64.b64encode(b).decode()
page, page_public = key_pair(page_secret)
plugin, plugin_public = key_pair(plugin_secret)
shared = page.exchange(ec.ECDH(), plugin.public_key())
assert shared == plugin.exchange(ec.ECDH(), page.public_key())

keys, exchanges = {}, []
for lane in ("input", "output"):
    for direction in ("page to plugin", "plugin to page"):
        keys[f"{direction} {lane}"] = hkdf(shared, SALT, f"{direction} {lane}".encode() + page_public + plugin_public)
    for n, (request, answer) in enumerate([('{"kind":"places"}', '{"ok":1}'), ("second", '{"error":"err.x"}'), ("", "третий")]):
        nonce = bytes(4) + struct.pack(">Q", n)
        seal = lambda d, t: b64(AESGCM(keys[f"{d} {lane}"]).encrypt(nonce, t.encode(), lane.encode()))
        exchanges.append({"lane": lane, "request": request, "sealedRequest": seal("page to plugin", request),
                          "answer": answer, "sealedAnswer": seal("plugin to page", answer)})

print(json.dumps({"pageSecret": b64(page_secret), "pagePublic": b64(page_public), "pluginSecret": b64(plugin_secret), "pluginPublic": b64(plugin_public),
                  "keys": {k: b64(v) for k, v in keys.items()}, "exchanges": exchanges}, indent=1, ensure_ascii=False))
