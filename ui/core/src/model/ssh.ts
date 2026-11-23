import { md5 } from "./md5";
// The kind named by an OpenSSH public key, in the person's words.
const ALGORITHM_WORDS: Readonly<Record<string, string>> = {
  "ssh-ed25519": "Ed25519",
  "ssh-rsa": "RSA",
  "ecdsa-sha2-nistp256": "ECDSA P-256",
  "ecdsa-sha2-nistp384": "ECDSA P-384",
  "ecdsa-sha2-nistp521": "ECDSA P-521",
  "sk-ssh-ed25519@openssh.com": "Ed25519 (FIDO)",
  "sk-ecdsa-sha2-nistp256@openssh.com": "ECDSA (FIDO)",
};
export function algorithmOf(publicKey: string): string | null {
  const kind = publicKey.trim().split(/\s+/)[0] ?? "";
  return ALGORITHM_WORDS[kind] ?? (kind || null);
}

/// The key's fingerprint in the form GitLab lists, MD5 as colon-separated
/// hex, worked out from the public key line; `null` for what is not one.
export function md5Fingerprint(publicKey: string): string | null {
  const blob = publicKey.trim().split(/\s+/)[1];
  if (!blob) return null;
  let raw: string;
  try {
    raw = atob(blob);
  } catch {
    return null;
  }
  const bytes = Uint8Array.from(raw, (c) => c.charCodeAt(0));
  return Array.from(md5(bytes), (b) => b.toString(16).padStart(2, "0")).join(":");
}

/// The ways a fingerprint is written: `ssh-keygen`'s default, the MD5 GitLab
/// lists, and the SHA-256 as colon-separated hex that some servers list.
export enum FingerprintFormat {
  Sha256 = "sha256",
  Md5 = "md5",
  Sha256Hex = "sha256hex",
}
/// `hint` is what the chip stands for, for its tooltip.
export const FINGERPRINT_FORMATS: readonly { format: FingerprintFormat; name: string; hint: string }[] = [
  { format: FingerprintFormat.Sha256, name: "SHA256", hint: "SHA256, base64 (ssh-keygen)" },
  { format: FingerprintFormat.Md5, name: "MD5", hint: "MD5, hex (GitLab)" },
  { format: FingerprintFormat.Sha256Hex, name: "HEX", hint: "SHA256, hex" },
];

/// A fingerprint in the format asked for, from the public key line and the
/// SHA-256 the key's item carries (`SHA256:` and unpadded base64); `null`
/// where the key does not give it.
export function fingerprintIn(format: FingerprintFormat, publicKey: string, sha256: string): string | null {
  switch (format) {
    case FingerprintFormat.Sha256:
      return sha256 || null;
    case FingerprintFormat.Md5:
      return md5Fingerprint(publicKey);
    case FingerprintFormat.Sha256Hex: {
      const b64 = sha256.replace(/^SHA256:/, "");
      if (!b64) return null;
      try {
        return Array.from(atob(b64), (c) => c.charCodeAt(0).toString(16).padStart(2, "0")).join(":");
      } catch {
        return null;
      }
    }
  }
}
