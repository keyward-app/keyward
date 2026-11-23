// Autofill: ⌘⇧L in another app brings the window up on the items for the
// site in front, and `> fill` on one types what the person picks into the
// field that was active there — the login and the password, one of them, the
// one-time code, or a card. Pure; the window carries out the effect.
import type { Key, Text } from "../i18n";
import { NodeKind, type Node } from "../path/directory";
import type { Verb } from "../path/query";
import { ItemKind, Level } from "../model/types";
import { isEnumValue } from "../model/enum";
import { type Preview, PreviewKind } from "./spec";

/// What a fill types.
export enum FillMode {
  Both = "both",
  Username = "username",
  Password = "password",
  Totp = "totp",
  Card = "card",
  /// One of the item's own fields, named after `custom:` in the line.
  Custom = "custom",
}

/// A fill's mode, and the item's own field it names when it is `Custom`.
export type FillWhat = { mode: FillMode; field?: string };

const CUSTOM = "custom:";

/// What the field in front looks like it wants.
export enum FillField {
  Username = "username",
  Password = "password",
  Totp = "totp",
  Card = "card",
  Other = "other",
}

/// What was in front at ⌘⇧L: the app, the site's domain if a browser showed
/// one, and whether the field lies in a form proven to be a login (one field
/// for each, side by side) — only then are both typed at once — and what the
/// field looks like it wants.
export type FillContext = { app: string; domain: string | null; loginPair: boolean; field: FillField };

export const FILL_VERB = "fill";

const k = (key: Key, args?: Record<string, string>): Text => (args ? { key, args } : { key });
export const fillable = (n: Node | null) => n?.kind === NodeKind.Item && !!n.item && !n.item.deleted && (n.item.kind === ItemKind.Login || n.item.kind === ItemKind.Card);

const LABEL: Record<FillMode, Key> = {
  [FillMode.Both]: "fill.both",
  [FillMode.Username]: "fill.username",
  [FillMode.Password]: "fill.password",
  [FillMode.Totp]: "fill.totp",
  [FillMode.Card]: "fill.card",
  [FillMode.Custom]: "fill.card",
};

/// What an item offers to type, in the order it is offered.
export function fillModes(n: Node): FillMode[] {
  const it = n.item!;
  if (it.kind === ItemKind.Card) return [FillMode.Card];
  return [FillMode.Both, FillMode.Username, FillMode.Password, ...(it.hasTotp ? [FillMode.Totp] : []), ...(it.fillFields.length ? [FillMode.Custom] : [])];
}

/// What the field in front asks for, among what the item offers: a code
/// field the code, a password field the password, a login field both where
/// the form is a login; otherwise the item's first.
function wanted(modes: readonly FillMode[], ctx: FillContext | null): FillMode {
  const want: Record<FillField, FillMode[]> = {
    [FillField.Totp]: [FillMode.Totp],
    [FillField.Password]: [FillMode.Password],
    [FillField.Card]: [FillMode.Card],
    [FillField.Username]: ctx?.loginPair ? [FillMode.Both, FillMode.Username] : [FillMode.Username],
    [FillField.Other]: ctx?.loginPair ? [FillMode.Both] : [],
  };
  // Both go only into a login form: elsewhere the first that fits one field.
  const fallback = modes.find((m) => m !== FillMode.Custom && (m !== FillMode.Both || ctx?.loginPair)) ?? modes[0]!;
  return (ctx ? want[ctx.field] : []).find((m) => modes.includes(m)) ?? fallback;
}

/// boundary: the mode the line names; when it names none, the one the field
/// in front asks for.
export function fillModeOf(n: Node, arg: string, ctx: FillContext | null = null): FillWhat | null {
  const a = arg.trim();
  const modes = fillModes(n);
  if (a === "") {
    const mode = wanted(modes, ctx);
    return mode === FillMode.Custom ? null : { mode };
  }
  if (a.toLowerCase().startsWith(CUSTOM)) {
    const field = n.item!.fillFields.find((f) => f.toLowerCase() === a.slice(CUSTOM.length).trim().toLowerCase());
    return field === undefined ? null : { mode: FillMode.Custom, field };
  }
  const mode = a.toLowerCase();
  return isEnumValue(FillMode, mode) && mode !== FillMode.Custom && modes.includes(mode) ? { mode } : null;
}

export function fillVerb(ctx: FillContext | null): Verb {
  return {
    id: FILL_VERB,
    name: k("fill.verb"),
    icon: "edit",
    applies: (n) => ctx !== null && fillable(n),
    preview: (dir, obj, arg): Preview => {
      const n = dir.node(obj);
      const what = fillModeOf(n, arg, ctx);
      const mode = what?.mode ?? null;
      const into = ctx?.app ?? "";
      const own = n.item!.fillFields.map((f) => ({ label: { raw: f }, arg: CUSTOM + f, on: what?.field === f }));
      return {
        kind: PreviewKind.Ready,
        target: obj,
        title: k("fill.title"),
        lede: k("fill.lede", { app: into }),
        form: [{ inputs: [{ id: "mode", label: k("fill.what"), choices: [...fillModes(n).filter((m) => m !== FillMode.Custom).map((m) => ({ label: k(LABEL[m]), arg: m, on: m === mode, ...(m === FillMode.Both && !ctx?.loginPair ? { off: k("fill.bothOff") } : {}) })), ...own] }] }],
        steps: [
          { title: k("fill.s1"), sub: k("fill.s1sub", { app: into }) },
          { title: k("fill.s2"), sub: k("fill.s2sub") },
        ],
        stays: [{ level: Level.Healthy, title: k("fill.stays"), sub: k("fill.staysSub") }],
        go: k("fill.go"),
        note: k("verb.fingerprint"),
        effect: what ? { fill: { itemId: n.item!.id, ...what } } : { none: true },
        ...(mode === null ? { blocked: k("fill.unknown") } : mode === FillMode.Both && !ctx?.loginPair ? { blocked: k("fill.bothOff") } : {}),
      };
    },
  };
}
