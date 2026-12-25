/// <reference types="vite/client" />
// The plugins' places on the new window's path. Each enabled plugin whose
// manifest says `places` is asked for them on its sealed road (the same one
// its declared screens travel); the answer is checked and made into a
// contribution by the core (`contributionOf`), with the plugin's own
// dictionary. A plugin brings no code to the window: what it can do is its
// verbs, which come back here as its actions. One plugin that does not
// answer stands loud in its place rather than taking the window down.
import { invoke } from "@tauri-apps/api/core";
import {
  CORE_VERBS,
  DOCUMENT_VERBS,
  ICONS,
  contributionOf,
  DeclaredBlockType,
  DeclaredKidType,
  failedContribution,
  withWriteVerbs,
  type Contribution,
  type DeclaredBlock,
  type DeclaredKid,
  type DeclaredPlace,
  type DeclaredPlaces,
  type DeclaredTarget,
  type PluginCall,
} from "@keyward/core";
import { act, places } from "./declared/channel";
import type { Manifest } from "./plugins/types";
import { wordsOf } from "./plugins/admin";
import { call } from "./plugins/call";

/// boundary: whether a plugin that probes applies here, as it answers.
async function available(plugin: string): Promise<boolean> {
  const r = await call<{ available: unknown }>(plugin, "available");
  if (typeof r?.available !== "boolean") throw new Error(`the plugin "${plugin}" answered "available" with something other than yes or no`);
  return r.available;
}

/// The separator between an account and an item in the ids plugins see
/// (the daemon's `ACCOUNT_SEP`): a plugin sees the items of every unlocked
/// account, the window only the active one's, under their own ids.
const ACCOUNT_SEP = "\u0001";

/// An item id as a plugin names it, in the window's: the active account's
/// loses its prefix; another account's has no place in this window (`null`).
function localId(id: string, active: string | null): string | null {
  const at = id.indexOf(ACCOUNT_SEP);
  if (at < 0) return id;
  return id.slice(0, at) === active ? id.slice(at + 1) : null;
}

/// boundary: a plugin's declaration with every item it points at named as the
/// window names it. What points at another account's item is left out: that
/// item is not in this window's graph. Payloads of actions are not touched:
/// they go back to the plugin, which knows its own ids.
export function localized(d: DeclaredPlaces, active: string | null): DeclaredPlaces {
  const item = (id: string) => localId(id, active);
  const target = (t: DeclaredTarget): DeclaredTarget | null => {
    if (!("item" in t)) return t;
    const id = item(t.item);
    return id === null ? null : { item: id };
  };
  return {
    ...d,
    places: d.places?.map((p): DeclaredPlace => {
      const kids = p.kids?.flatMap((k): DeclaredKid[] => {
        if (k.type !== DeclaredKidType.Item) return [k];
        const id = item(k.id);
        return id === null ? [] : [{ ...k, id }];
      });
      // A page's refs and findings point at items too.
      const blocks = (bs: DeclaredBlock[]): DeclaredBlock[] =>
        bs.flatMap((b): DeclaredBlock[] => {
          if (b.type !== DeclaredBlockType.Ref && b.type !== DeclaredBlockType.Finding) return [b];
          if (!b.to) return [b];
          const to = target(b.to);
          return to ? [{ ...b, to }] : [];
        });
      const page = p.page && { ...p.page, sections: p.page.sections.map((s) => ({ ...s, blocks: blocks(s.blocks) })) };
      return { ...p, ...(kids ? { kids } : {}), ...(page ? { page } : {}) };
    }),
    marks: d.marks?.flatMap((m) => (item(m.item) === null ? [] : [{ ...m, item: item(m.item)! }])),
    lines: d.lines?.flatMap((l) => (item(l.item) === null ? [] : [{ ...l, item: item(l.item)! }])),
    verbs: d.verbs?.map((v) => ({ ...v, uses: v.uses.flatMap((u) => { const on = target(u.on); return on ? [{ ...u, on }] : []; }) })),
    topology: d.topology && {
      ...d.topology,
      points: d.topology.points.flatMap((p) => { const at = target(p.at); return at ? [{ ...p, at }] : []; }),
      edges: d.topology.edges.flatMap((e) => { const a = target(e.a); const b = target(e.b); return a && b ? [{ ...e, a, b }] : []; }),
      findings: d.topology.findings?.flatMap((f) => { const focus = target(f.focus); return focus ? [{ ...f, focus }] : []; }),
    },
  };
}

export type PluginPlaces = {
  contributions: Contribution[];
  /// The soonest any plugin asked to be asked again, or `null`.
  refreshMs: number | null;
};

/// The places of every enabled plugin that declares them.
/// `inflight`: an already-started invoke("plugins") to reuse, avoiding a
/// duplicate call when pluginList runs in parallel.
export async function pluginPlaces(inflight?: Promise<unknown>): Promise<PluginPlaces> {
  const list = await (inflight ?? invoke<Manifest[]>("plugins")) as Manifest[];
  const ours = list.filter((m) => m.enabled && m.places);
  const active = ours.length ? (await invoke<{ active: string | null }>("vault_accounts")).active : null;
  const asked = await Promise.all(
    ours.map(async (m) => {
      try {
        // A plugin that applies only where it says so (the server's admin
        // panel) is asked first; one that says no adds no place.
        if (m.probe && !(await available(m.id))) return null;
        return { m, d: localized((await places(m.id)) as DeclaredPlaces, active) };
      } catch (e) {
        return { m, e };
      }
    }),
  );
  const answers = asked.filter((a) => a !== null);
  const taken = new Set<string>([...withWriteVerbs(CORE_VERBS).map((v) => v.id), ...DOCUMENT_VERBS]);
  const contributions: Contribution[] = [];
  let refreshMs: number | null = null;
  for (const a of answers) {
    const icon = ICONS.has(a.m.icon) ? a.m.icon : "info";
    if ("e" in a) {
      console.error(`the plugin "${a.m.id}" did not give its places`, a.e);
      contributions.push(failedContribution(a.m.id, a.m.title, icon, reasonOf(a.e)));
      continue;
    }
    try {
      const c = contributionOf(a.m.id, a.d, { words: wordsOf(a.m.id), icons: ICONS, taken });
      for (const v of c.verbs ?? []) taken.add(v.id);
      contributions.push(c);
      const ms = a.d.refresh_ms;
      if (typeof ms === "number" && ms > 0) refreshMs = refreshMs === null ? ms : Math.min(refreshMs, ms);
    } catch (e) {
      console.error(`the plugin "${a.m.id}" declared places that do not hold together`, e);
      contributions.push(failedContribution(a.m.id, a.m.title, icon, reasonOf(e)));
    }
  }
  return { contributions, refreshMs };
}

/// Carries out one of a plugin's actions; the reply as it came, for the core
/// to read (a screen to go to, a drawer, a dialogue, a toast).
export async function pluginAct(call: PluginCall): Promise<unknown> {
  return act(call.plugin, call.op, call.payload);
}

const reasonOf = (e: unknown) => (e instanceof Error ? e.message : String(e));
