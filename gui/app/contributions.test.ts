import { describe, expect, it } from "vitest";
import { DeclaredBlockType, DeclaredKidType, Level, EdgeKind, type DeclaredPlaces } from "@keyward/core";
import { localized } from "./contributions";

const MINE = "me@vault";
const sep = "\u0001";

describe("a plugin's items in the window's words", () => {
  const d = {
    root: { id: "", parent: "", name: { raw: "k" }, icon: "cluster", level: Level.Healthy },
    places: [{ id: "a", parent: "", name: { raw: "a" }, icon: "cluster", level: Level.Healthy, kids: [{ type: DeclaredKidType.Item, id: `${MINE}${sep}k1` }, { type: DeclaredKidType.Item, id: `other${sep}k2` }, { type: DeclaredKidType.Gap }] }],
    marks: [{ item: `${MINE}${sep}k1`, level: Level.Warning, why: { raw: "w" }, short: { raw: "w" } }, { item: `other${sep}k2`, level: Level.Warning, why: { raw: "w" }, short: { raw: "w" } }],
    lines: [{ from: "a", item: `other${sep}k2`, kind: EdgeKind.Route, words: { raw: "x" }, short: { raw: "x" } }],
  } as unknown as DeclaredPlaces;

  it("strips the active account's prefix and leaves out another account's items", () => {
    const r = localized(d, MINE);
    expect(r.places![0]!.kids).toEqual([{ type: DeclaredKidType.Item, id: "k1" }, { type: DeclaredKidType.Gap }]);
    expect(r.marks!.map((m) => m.item)).toEqual(["k1"]);
    expect(r.lines).toEqual([]);
  });

  it("leaves a plain id as it is", () => {
    const plain = { ...d, marks: [{ ...d.marks![0]!, item: "k9" }] } as DeclaredPlaces;
    expect(localized(plain, MINE).marks![0]!.item).toBe("k9");
  });

  it("localizes the refs and findings on a place's page", () => {
    const page = {
      sections: [{ title: { raw: "s" }, blocks: [
        { type: DeclaredBlockType.Ref, to: { item: `${MINE}${sep}k1` } },
        { type: DeclaredBlockType.Ref, to: { item: `other${sep}k2` } },
        { type: DeclaredBlockType.Ref, to: { place: "a" } },
        { type: DeclaredBlockType.Finding, level: Level.Warning, title: { raw: "f" }, to: { item: `other${sep}k2` } },
        { type: DeclaredBlockType.Para, text: { raw: "p" } },
      ] }],
    };
    const r = localized({ ...d, places: [{ ...d.places![0]!, page }] } as unknown as DeclaredPlaces, MINE);
    const blocks = r.places![0]!.page!.sections[0]!.blocks;
    expect(blocks.map((b) => ("to" in b ? b.to : b.type))).toEqual([{ item: "k1" }, { place: "a" }, DeclaredBlockType.Para]);
  });
});
