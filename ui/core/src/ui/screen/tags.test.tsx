// @vitest-environment happy-dom
// A form's tags field: what is typed filters the offers, an arrow lights
// one, Enter takes the lit one or the word as typed, a comma takes it too,
// Backspace on an empty input gives the last back, and the form is sent the
// chosen words joined by commas — Enter with nothing typed sends it.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { Lang, setLang } from "../../i18n";
import { FieldKind, ScreenNodeType, Tone, type ScreenAction, type ScreenNode } from "../../plugin/screen";
import { ScreenContext, type ScreenCtx } from "./context";
import { Nodes } from "./Nodes";

(globalThis as unknown as { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const FORM: ScreenNode = {
  type: ScreenNodeType.Form,
  fields: [{ id: "policies", label: { raw: "Policies" }, spec: { kind: FieldKind.Tags, options: ["deploy", "ro-dev", "ro-prod"] } }],
  submit: { title: { raw: "Issue" }, tone: Tone.Plain, primary: true, disabled: false, busy: false, action: { op: "issue", payload: null } },
};

describe("a tags field", () => {
  let host: HTMLDivElement;
  let root: Root;
  let sent: Record<string, string>[];
  beforeEach(() => {
    setLang(Lang.En);
    sent = [];
    host = document.createElement("div");
    document.body.appendChild(host);
    root = createRoot(host);
    const run = vi.fn(async (_a: ScreenAction, form?: Readonly<Record<string, string>> | null) => {
      sent.push({ ...form });
      return null;
    });
    const ctx = { run } as unknown as ScreenCtx;
    act(() =>
      root.render(
        <ScreenContext.Provider value={ctx}>
          <Nodes nodes={[FORM]} />
        </ScreenContext.Provider>,
      ),
    );
  });
  afterEach(() => {
    act(() => root.unmount());
    host.remove();
    setLang(Lang.Ru);
  });

  const input = () => host.querySelector<HTMLInputElement>('input[role="combobox"]')!;
  const offers = () => [...host.querySelectorAll(".stags-pop button")].map((b) => b.textContent);
  const lit = () => host.querySelector(".stags-pop button.lit")?.textContent;
  const chips = () => [...host.querySelectorAll(".stag")].map((c) => c.textContent);
  const type = async (v: string) => {
    const el = input();
    const set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!;
    await act(async () => {
      set.call(el, v);
      el.dispatchEvent(new Event("input", { bubbles: true }));
    });
  };
  const key = async (k: string) => {
    await act(async () => {
      const e = new KeyboardEvent("keydown", { key: k, bubbles: true, cancelable: true });
      // A form's Enter is the browser's; here it is done by hand when not prevented.
      if (!input().dispatchEvent(e) && k === "Enter") return;
      if (k === "Enter") host.querySelector("form")!.requestSubmit();
    });
  };

  it("offers the known ones on focus, filters them as typed, and takes the lit one", async () => {
    await act(async () => input().focus());
    expect(offers()).toEqual(["deploy", "ro-dev", "ro-prod"]);
    expect(lit()).toBeUndefined();
    await type("ro");
    expect(offers()).toEqual(["ro-dev", "ro-prod"]);
    expect(lit()).toBe("ro-dev");
    await key("ArrowDown");
    expect(lit()).toBe("ro-prod");
    await key("Enter");
    expect(chips()).toEqual(["ro-prod"]);
    expect(input().value).toBe("");
    expect(offers()).toEqual(["deploy", "ro-dev"]);
    expect(sent).toEqual([]);
  });

  it("takes a word nobody offered, by Enter or a comma, and gives the last back on Backspace", async () => {
    await act(async () => input().focus());
    await type("ci-runner");
    expect(offers()).toEqual([]);
    await key("Enter");
    await type("deploy,");
    expect(chips()).toEqual(["ci-runner", "deploy"]);
    await key("Backspace");
    expect(chips()).toEqual(["ci-runner"]);
  });

  it("sends the chosen words joined by commas, Enter on an empty input sending the form", async () => {
    await act(async () => input().focus());
    await type("deploy");
    await key("Enter");
    await type("ro-dev");
    await key("Enter");
    await act(async () => host.querySelector<HTMLButtonElement>(".stag button")!.click());
    expect(chips()).toEqual(["ro-dev"]);
    await type("ops");
    await key("Enter");
    await key("Enter");
    expect(sent).toEqual([{ policies: "ro-dev,ops" }]);
  });
});
