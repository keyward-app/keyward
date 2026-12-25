// What is open of plugins' screens: a direct place's screen stands by itself
// and is come back to, never closed.
import { describe, expect, it } from "vitest";
import type { Contribution } from "../../path/directory";
import type { ScreenPage } from "../../plugin/screen";
import { ScreenStore } from "./store";

const declares = (direct: Record<string, string>) => [{ id: "hc", direct } as unknown as Contribution];
const page = { chips: [], actions: [], body: [] } as ScreenPage;

describe("a direct place's screen", () => {
  it("stands at once, the same object from one reading to the next", () => {
    const s = new ScreenStore();
    let told = 0;
    s.subscribe(() => told++);
    s.declare(declares({ n: "conn/a" }));
    const v = s.get("n");
    expect(v).toMatchObject({ plugin: "hc", route: "conn/a" });
    s.declare(declares({ n: "conn/a" }));
    expect(s.get("n")).toBe(v);
    expect(told).toBe(1);
  });

  it("is asked again, and is not closed", () => {
    const s = new ScreenStore();
    s.declare(declares({ n: "conn/a" }));
    s.refresh("n");
    expect(s.get("n")).toMatchObject({ route: "conn/a", epoch: 1 });
    s.patch("n", "hc", { drawer: page });
    expect(s.closeTop("n")).toBe(true);
    expect(s.closeTop("n")).toBe(false);
    expect(s.get("n")?.route).toBe("conn/a");
  });

  it("is come back to from another route", () => {
    const s = new ScreenStore();
    s.declare(declares({ n: "" }));
    s.patch("n", "hc", { route: "conn/new" });
    expect(s.isDirect("n")).toBe(false);
    expect(s.closeTop("n")).toBe(true);
    expect(s.get("n")?.route).toBe("");
  });

  it("follows what is declared: a connection added, then forgotten", () => {
    const s = new ScreenStore();
    s.declare(declares({ n: "" }));
    s.patch("n", "hc", { route: "conn/a" });
    s.declare(declares({ n: "conn/a" }));
    expect(s.isDirect("n")).toBe(true);
    s.patch("n", "hc", { route: "" });
    s.declare(declares({ n: "" }));
    expect(s.isDirect("n")).toBe(true);
    s.declare([]);
    expect(s.get("n")).toBeNull();
  });

  it("goes with the session", () => {
    const s = new ScreenStore();
    s.declare(declares({ n: "" }));
    s.clear();
    expect(s.get("n")).toBeNull();
  });
});
