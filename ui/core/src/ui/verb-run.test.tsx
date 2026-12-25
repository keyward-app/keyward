// @vitest-environment happy-dom
// What Enter and a click run: a copy at once, a password change only from its
// preview, and nothing at all when a line merely opens or is completed.
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { App } from "./App";
import { DemoBackend } from "../demo-backend";
import { Lang, setLang } from "../i18n";

vi.mock("./tokens", () => ({ tokenPx: () => 320 }));
(globalThis as unknown as { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
const flush = () => act(async () => void (await new Promise((r) => setTimeout(r, 20))));

const AWS = "personal › work › aws-production";
let host: HTMLDivElement;
let root: Root;
let b: DemoBackend;
let line = "";
beforeEach(() => {
  setLang(Lang.Ru);
  line = "";
  host = document.createElement("div");
  document.body.appendChild(host);
  root = createRoot(host);
  b = new DemoBackend();
});
afterEach(() => {
  act(() => root.unmount());
  host.remove();
});

async function open(at: string) {
  act(() => root.render(<App backend={b} line={at} onLine={(l) => (line = l)} autoBiometric={false} />));
  await flush();
  await flush();
}
const input = () => host.querySelector<HTMLInputElement>(".qline input")!;
async function type(words: string) {
  await act(async () => {
    input().focus();
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!.call(input(), words);
    input().dispatchEvent(new Event("input", { bubbles: true }));
  });
}
async function press(key: string, on: EventTarget, repeat = false) {
  await act(async () => void on.dispatchEvent(new KeyboardEvent("keydown", { key, repeat, bubbles: true, cancelable: true })));
  await flush();
}

it("copies on Enter and goes back to the item", async () => {
  await open(AWS);
  await type("> copy password");
  await press("Enter", input());
  expect(b.lastCopied).not.toBeNull();
  expect(line).not.toContain(">");
});

it("copies nothing when the line opens on the verb", async () => {
  await open(`${AWS} > copy password`);
  expect(b.lastCopied).toBeNull();
});

it("copies nothing when the verb is completed with Tab", async () => {
  await open(AWS);
  await type("> copy password");
  await press("Tab", input());
  expect(b.lastCopied).toBeNull();
});

it("changes a password only on a second Enter, not on the first one held", async () => {
  await open(AWS);
  await type("> rotate");
  await press("Enter", input());
  expect(host.querySelector("button[data-confirm]")).not.toBeNull();
  await press("Enter", document.body, true);
  expect(host.querySelector("button[data-confirm]")!.getAttribute("aria-busy")).toBeNull();
  expect(host.querySelector(".vbar [role=alert]")).toBeNull();
  // This app has no writes: that it was refused shows that it was run.
  await press("Enter", document.body);
  expect(host.querySelector(".vbar [role=alert]")).not.toBeNull();
});

const deleted = (id: string) => b.catalog().then((c) => c.items.find((i) => i.id === id)?.deleted);
const button = (words: string) => [...host.querySelectorAll<HTMLButtonElement>(".doc:not(.ghost) button")].find((x) => x.textContent!.trim() === words || x.getAttribute("aria-label") === words)!;
const settled = () => act(async () => void (await new Promise((r) => setTimeout(r, 500))));

it("restores an item from its row in the trash and stays there while others are left", async () => {
  await b.trash(["wifi", "travel"]);
  await open("trash");
  const row = [...host.querySelectorAll(".ref")].find((x) => x.textContent!.includes("Wi"))!;
  await act(async () => row.querySelector("button")!.click());
  await settled();
  expect(await deleted("wifi")).toBe(false);
  expect(await deleted("travel")).toBe(true);
  expect(line).toBe("trash");
});

it("empties the trash only when confirmed, and touches nothing outside it", async () => {
  await b.trash(["wifi", "travel"]);
  const before = (await b.catalog()).items.length;
  await open("trash");
  await act(async () => button("Очистить корзину").click());
  await flush();
  expect((await b.catalog()).items).toHaveLength(before);
  await act(async () => host.querySelector<HTMLButtonElement>("button[data-confirm]")!.click());
  await settled();
  expect((await b.catalog()).items).toHaveLength(before - 2);
  expect(await deleted("wifi")).toBeUndefined();
  expect(line).toBe("");
});

it("keeps the item and the place when the server refuses to delete it for good", async () => {
  await b.trash(["wifi"]);
  b.purge = () => Promise.reject(new Error("no"));
  await open("trash");
  await act(async () => host.querySelector<HTMLElement>(".ref")!.click());
  await flush();
  await act(async () => button("Удалить навсегда").click());
  await flush();
  await act(async () => host.querySelector<HTMLButtonElement>("button[data-confirm]")!.click());
  await settled();
  expect(await deleted("wifi")).toBe(true);
  expect(line).toContain("purge");
});
