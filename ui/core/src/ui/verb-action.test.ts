// Verb execution safety: which verbs run immediately on explicit Enter/click,
// and which ones always need a preview confirm.
import { describe, expect, it, beforeEach } from "vitest";
import { setLang, Lang } from "../i18n";
import { IMMEDIATE_VERBS, verbRunsImmediately } from "./VerbPreview";

beforeEach(() => setLang(Lang.En));

describe("verbRunsImmediately allowlist", () => {
  it.each([
    ["copy password", true],
    ["copy totp", true],
    ["copy username", true],
    ["copy number", true],
    ["lock", true],
    ["restore", true],
  ])("verb %s is in the immediate allowlist: %s", (id, expected) => {
    expect(verbRunsImmediately(id)).toBe(expected);
  });

  it.each([
    ["rotate", false],
    ["trash", false],
    ["purge", false],
    ["empty trash", false],
    ["merge", false],
    ["new", false],
    ["edit", false],
    ["map", false],
    ["invite", false],
    ["require 2fa", false],
  ])("verb %s is NOT in the immediate allowlist: %s", (id, expected) => {
    expect(verbRunsImmediately(id)).toBe(expected);
  });

  it("IMMEDIATE_VERBS only contains the allowlisted ids", () => {
    expect(IMMEDIATE_VERBS).toEqual(new Set(["copy password", "copy totp", "copy username", "copy number", "lock", "restore"]));
  });

  it("rotate is not immediate (must show preview)", () => {
    expect(verbRunsImmediately("rotate")).toBe(false);
  });

  it("trash is not immediate (must show preview)", () => {
    expect(verbRunsImmediately("trash")).toBe(false);
  });
});
