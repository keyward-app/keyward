import { describe, expect, it } from "vitest";
import { FingerprintFormat, fingerprintIn, md5Fingerprint } from "./ssh";

describe("the MD5 fingerprint", () => {
  it("matches what ssh-keygen -E md5 prints", () => {
    expect(md5Fingerprint("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIACnh8bnnktS8RgGbWJqbI4+BOKen7uiuFML8UogMdp+ test@keyward")).toBe("ed:1a:36:d6:4d:61:e5:66:05:b5:cd:24:b2:7a:3a:6a");
  });
  it("is null for what is not a public key", () => {
    expect(md5Fingerprint("")).toBeNull();
    expect(md5Fingerprint("ssh-rsa !!!")).toBeNull();
  });
});

describe("a fingerprint in each format", () => {
  const key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIACnh8bnnktS8RgGbWJqbI4+BOKen7uiuFML8UogMdp+ test@keyward";
  const sha = "SHA256:/isoPc4zsyI5eGGgBTllIrgXx/hHi7HWN3AqKBECz5w";
  it("gives the three forms of one key", () => {
    expect(fingerprintIn(FingerprintFormat.Sha256, key, sha)).toBe(sha);
    expect(fingerprintIn(FingerprintFormat.Md5, key, sha)).toBe("ed:1a:36:d6:4d:61:e5:66:05:b5:cd:24:b2:7a:3a:6a");
    expect(fingerprintIn(FingerprintFormat.Sha256Hex, key, sha)).toMatch(/^([0-9a-f]{2}:){31}[0-9a-f]{2}$/);
  });
  it("gives nothing for a key without one", () => {
    expect(fingerprintIn(FingerprintFormat.Sha256, "", "")).toBeNull();
    expect(fingerprintIn(FingerprintFormat.Sha256Hex, "", "")).toBeNull();
  });
});
