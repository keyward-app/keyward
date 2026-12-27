// @vitest-environment happy-dom
// The recovery phrase in the window: asked for after unlocking, made, typed
// back, and a new password from it at the gate. The demo's phrase only.
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { type Account, ChangeKind, ServerKind, SessionState } from "../backend";
import { DEMO_PHRASE, DEMO_WRONG, DemoBackend, type DemoOptions } from "../demo-backend";
import { Lang, setLang } from "../i18n";
import { LanguageChoice, RecoveryState } from "../settings/types";
import { App } from "./App";

// The window measures its layout tokens from the CSS, which this page has none of.
vi.mock("./tokens", () => ({ tokenPx: () => 320 }));
const caught: unknown[] = [];
(globalThis as unknown as { reportError: (e: unknown) => void }).reportError = (e) => void caught.push(e);
(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
const demo = (o: DemoOptions = {}) => new DemoBackend({ settings: { language: LanguageChoice.En }, ...o });
const WORDS = DEMO_PHRASE.split(" ");
const flush = () => act(async () => void (await new Promise((r) => setTimeout(r, 20))));

describe("the recovery phrase", () => {
  let host: HTMLDivElement;
  let root: Root;
  beforeEach(() => {
    setLang(Lang.En);
    host = document.createElement("div");
    document.body.appendChild(host);
    root = createRoot(host);
  });
  afterEach(() => {
    expect(caught.splice(0).map(String)).toEqual([]);
    act(() => root.unmount());
    host.remove();
    setLang(Lang.Ru);
  });
  const open = async (b: DemoBackend, line = "") => {
    act(() => root.render(<App backend={b} line={line} autoBiometric={false} />));
    await flush();
    await flush();
  };
  const button = (words: string) => [...host.querySelectorAll("button")].find((x) => x.textContent?.includes(words));
  const press = async (words: string) => {
    const b = button(words);
    if (!b) throw new Error(`no button "${words}" in: ${host.textContent}`);
    if (b.disabled) throw new Error(`the button "${words}" is disabled`);
    await act(async () => b.click());
    await flush();
  };
  const input = (label: string) => {
    const el = [...host.querySelectorAll("input")].find((i) => i.getAttribute("aria-label") === label || i.closest("label")?.textContent?.startsWith(label));
    if (!el) throw new Error(`no field "${label}"`);
    return el;
  };
  const type = (label: string, value: string) =>
    act(async () => {
      const el = input(label);
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!.call(el, value);
      el.dispatchEvent(new Event("input", { bubbles: true }));
    });
  const typeWords = async (words: string[]) => {
    for (const [i, w] of words.entries()) await type(`Word ${i + 1}`, w);
  };
  const shown = () => [...host.querySelectorAll(".rec-w")].map((x) => x.textContent);

  it("is asked for after opening, made, typed back, and then the vault stands", async () => {
    const b = demo({ recovery: RecoveryState.Missing });
    await open(b);
    expect(host.textContent).toContain("Create your recovery phrase");
    await press("Create a phrase");
    await type("Master password", "correct horse");
    await press("Show the words");
    expect(shown()).toEqual(WORDS);
    expect(host.textContent).toContain("K7-Q2");
    await press("It is on paper");
    expect(host.textContent).not.toContain(WORDS[0]);
    await typeWords([...WORDS.slice(0, 23), "wrong"]);
    await press("Check the phrase");
    expect(host.querySelector('[role="alert"]')?.textContent).toContain("one of them is wrong");
    // One mistake does not cost the other words.
    expect(input("Word 1").value).toBe(WORDS[0]);
    expect(b.calls).not.toContain("recovery:confirm");
    await type("Word 24", WORDS[23]!);
    await press("Check the phrase");
    expect(b.calls).toContain("recovery:confirm");
    expect(b.calls).toContain("recovery:drop");
    expect(host.textContent).toContain("checked and works");
    expect(host.textContent).not.toContain("old phrase");
    await press("Done");
    expect(host.querySelector(".gate")).toBeNull();
  });

  it("can wait, and is asked for again at the next opening", async () => {
    const b = demo({ recovery: RecoveryState.Pending });
    await open(b);
    expect(host.textContent).toContain("not checked yet");
    await press("Open the vault for now");
    expect(host.querySelector(".gate")).toBeNull();
    await act(async () => b.lock());
    await flush();
    await act(async () => b.unlock("x"));
    await flush();
    expect(host.textContent).toContain("not checked yet");
  });

  it("is asked for when another open account takes the window", async () => {
    const b = demo();
    await open(b);
    expect(host.querySelector(".gate")).toBeNull();
    const session = b.session.bind(b);
    b.session = async () => ({ ...(await session()), email: "other@example.com" }) as Awaited<ReturnType<typeof session>>;
    b.recoveryStatus = async () => ({ state: RecoveryState.Missing, confirmedAt: null, pendingId: null, pendingSince: null });
    await act(async () => b.unlock("x"));
    await flush();
    expect(host.textContent).toContain("Create your recovery phrase");
  });

  it("does not stand in the way of a checked phrase, a server without them, or a failure to tell", async () => {
    await open(demo());
    expect(host.querySelector(".gate")).toBeNull();
    for (const answer of [async () => null, async () => Promise.reject(new Error("err.noTokens"))]) {
      act(() => root.unmount());
      root = createRoot(host);
      const b = demo({ recovery: RecoveryState.Missing });
      (b as unknown as { recoveryStatus: unknown }).recoveryStatus = answer;
      await open(b);
      expect(host.querySelector(".gate")).toBeNull();
    }
  });

  it("asks for the second factor's code only when it is needed, the password kept", async () => {
    const b = demo({ recovery: RecoveryState.Missing, twoFactor: true });
    await open(b);
    await press("Create a phrase");
    await type("Master password", "correct horse");
    await press("Show the words");
    expect(host.querySelector('[role="alert"]')).toBeNull();
    expect(input("Master password").value).toBe("correct horse");
    await type("Two-step code", DEMO_WRONG);
    await press("Show the words");
    expect(host.querySelector('[role="alert"]')).not.toBeNull();
    await type("Two-step code", "123456");
    await press("Show the words");
    expect(shown()).toEqual(WORDS);
  });

  it("never replaces another device's phrase without asking", async () => {
    const b = demo({ recovery: RecoveryState.Missing });
    await open(b);
    await press("Create a phrase");
    // The other device was quicker.
    await b.recoveryCreate({ password: "x", code: null, replacePending: null });
    b.calls.length = 0;
    await type("Master password", "correct horse");
    await press("Show the words");
    expect(b.calls).toEqual([]);
    expect(host.querySelector('[role="alert"]')?.textContent).toContain("Another device");
    expect(host.textContent).toContain("not checked yet");
    await press("make a new one");
    expect(host.textContent).toContain("will stop working");
    await type("Master password", "correct horse");
    await press("Show the words");
    expect(b.calls).toEqual(["recovery:create new"]);
  });

  it("is replaced from the Account page, the old one said to stop working only after the check", async () => {
    const b = demo();
    await open(b, "settings › settings-account");
    await press("Replace");
    expect(host.textContent).toContain("works until you check the new one");
    await type("Master password", "correct horse");
    await press("Show the words");
    expect(host.textContent).not.toContain("no longer works");
    await press("It is on paper");
    await typeWords(WORDS);
    await press("Check the phrase");
    expect(host.textContent).toContain("no longer works");
    await press("Done");
    expect(host.textContent).toContain("Checked on");
  });

  it("gives a locked vault a new password, and keeps the words through a refusal", async () => {
    const b = demo({ start: SessionState.Locked });
    await open(b);
    await press("I have a recovery phrase");
    await typeWords(WORDS);
    await type("New password", "short");
    await type("Repeat it", "short");
    await press("Save and open");
    expect(host.querySelector('[role="alert"]')?.textContent).toContain("12");
    await type("New password", "a long new password");
    await press("Save and open");
    expect(host.querySelector('[role="alert"]')?.textContent).toContain("do not match");
    expect(b.calls).toEqual([]);
    expect(input("Word 24").value).toBe(WORDS[23]);
    await type("Repeat it", "a long new password");
    await press("Save and open");
    expect(b.calls.filter((c) => c.startsWith("recovery"))).toEqual(["recovery:reset -"]);
    expect(host.querySelector(".gate")).toBeNull();
  });

  it("goes on to a sign-in when the password is new but signing in failed", async () => {
    const b = demo({ start: SessionState.Locked });
    b.recoveryReset = async () => {
      throw new Error('err.recoveredSignIn {"reason":"offline"}');
    };
    await open(b);
    await press("I have a recovery phrase");
    await typeWords(WORDS);
    await type("New password", "a long new password");
    await type("Repeat", "a long new password");
    await press("Save and open");
    expect(host.querySelector('[role="alert"]')?.textContent).toContain("The new password is set");
    expect(button("I have a recovery phrase")).toBeTruthy();
    expect(() => input("Word 1")).toThrow();
    expect(input("Master password").value).toBe("");
  });

  it("drops words that come after the vault was locked", async () => {
    const b = demo({ recovery: RecoveryState.Missing });
    await open(b);
    const create = b.recoveryCreate.bind(b);
    let answer = () => {};
    b.recoveryCreate = async (i) => {
      await new Promise<void>((r) => (answer = r));
      return create(i);
    };
    await press("Create a phrase");
    await type("Master password", "correct horse");
    await press("Show the words");
    await act(async () => b.lock());
    await flush();
    b.calls.length = 0;
    await act(async () => answer());
    await flush();
    expect(b.calls).toContain("recovery:drop");
    expect(shown()).toEqual([]);
  });

  it("starts over when another account takes the window over the words", async () => {
    const b = demo({ recovery: RecoveryState.Missing });
    await open(b);
    await press("Create a phrase");
    await type("Master password", "correct horse");
    await press("Show the words");
    expect(shown()).toEqual(WORDS);
    const session = b.session.bind(b);
    b.session = async () => ({ ...(await session()), email: "other@example.com" }) as never;
    await act(async () => (b as unknown as { emit: (c: unknown) => void }).emit({ kind: ChangeKind.Session }));
    await flush();
    await flush();
    expect(shown()).toEqual([]);
    expect(b.calls).toContain("recovery:drop");
    expect(host.textContent).toContain("not checked yet");
  });

  it("works on a clean Mac: the server and the email are typed first", async () => {
    const b = demo({ start: SessionState.NeedsSetup, chooseServer: true });
    await open(b);
    await press("I have a recovery phrase");
    await typeWords(WORDS);
    await type("New password", "a long new password");
    await type("Repeat it", "a long new password");
    expect(button("Save and open")!.disabled).toBe(true);
    await type("Address", "pass.example.com");
    await type("Email", "me@example.com");
    await press("Save and open");
    expect(b.calls.filter((c) => c.startsWith("recovery"))).toEqual(["recovery:reset https://pass.example.com me@example.com"]);
  });

  it("is not offered for an account on a Bitwarden server", async () => {
    const offered = async (kind?: ServerKind) => {
      act(() => root.unmount());
      root = createRoot(host);
      const b = demo({ start: SessionState.Locked, accounts: true });
      const own: Account = { id: "own", email: "me@example.com", server: "https://x.example", ...(kind ? { kind } : {}), active: true, state: SessionState.Locked };
      b.accounts = async () => [own];
      await open(b);
      return !!button("I have a recovery phrase");
    };
    expect(await offered()).toBe(false);
    expect(await offered(ServerKind.Keyward)).toBe(true);
  });

  it("spreads pasted words, numbers and all, over the fields", async () => {
    await open(demo({ start: SessionState.Locked }));
    await press("I have a recovery phrase");
    await act(async () => {
      const e = new Event("paste", { bubbles: true, cancelable: true });
      Object.assign(e, { clipboardData: { getData: () => WORDS.map((w, i) => `${i + 1}. ${w}`).join("\n") } });
      input("Word 1").dispatchEvent(e);
    });
    expect(WORDS.map((_, i) => input(`Word ${i + 1}`).value)).toEqual(WORDS);
    expect(host.textContent).toContain("24 of 24");
  });
});
