// What the old client's own map code (ui/core/src/map) makes of the same input, for the Swift port to be held against.
//
//   cd ios/KeywardKit/Tests/KeywardPluginsTests && bun Tools/map_golden.ts > Fixtures/map.json
//
// The input is dumped beside the output, so the Swift tests need neither bun nor ui/.
const core = new URL("../../../../../ui/core/src/", import.meta.url).pathname;
const { DEMO, DEMO_NOW } = await import(core + "demo.ts");
const { demoContributions } = await import(core + "demo-backend.ts");
const { Directory, NodeKind, ResultGroup } = await import(core + "path/directory.ts");
const { contributionOf } = await import(core + "plugin/declared.ts");
const { registerWords } = await import(core + "i18n/index.ts");
const { mapModel } = await import(core + "map/model.ts");
const L = await import(core + "map/layout.ts");

const T = { top: 72, bottom: 32, gap: 56, maxStep: 136, minLaneGap: 48, maxLaneGap: 320, minWidth: 560, padX: 16, cap: 288, u: 8 };
const ssh = (await Bun.file(new URL("../Fixtures/ssh.json", import.meta.url)).json()).places;
// The fixture has no dictionary; the old client wants every word to be in one.
const entries = Object.fromEntries([...JSON.stringify(ssh).matchAll(/"key":"([^"]+)"/g)].map((m) => [m[1], m[1]]));
const words: any = { ru: entries, en: entries };

function graphOf(dir: any) {
  const { reusePartners } = REASONS;
  const live = dir.catalog.items.filter((i: any) => dir.has(`item:${i.id}`) && !i.deleted);
  const boxes = [...dir.catalog.folders.map((f: any) => `folder:${f.id}`), ...dir.catalog.collections.map((c: any) => `collection:${c.id}`)].filter((id) => dir.has(id));
  for (const i of live) for (const h of dir.node(`item:${i.id}`).home.slice(0, -1)) if (!boxes.includes(h)) boxes.push(h);
  const nameOf = (id: string) => dir.node(id).name;
  return {
    items: live.map((i: any) => {
      const n = dir.node(`item:${i.id}`);
      return { id: n.id, kind: i.kind, name: i.name, level: n.level, short: n.short ?? null, shared: !!i.orgId, home: n.home.at(-2), path: n.home.slice(0, -1).map(nameOf), partners: reusePartners(i, dir.catalog).map((p: any) => `item:${p.id}`) };
    }),
    boxes: boxes.map((id) => {
      const n = dir.node(id), org = dir.orgOf(id);
      return { id, name: n.name, kind: n.kind === NodeKind.Collection ? "collection" : n.kind === NodeKind.Folder ? "folder" : "root", org: org && dir.node(org).name, level: n.level, items: dir.kidIds(id).filter((k: string) => k.startsWith("item:")), count: n.count ?? 0 };
    }),
    members: dir.catalog.members.map((m: any) => ({ id: `member:${m.id}`, org: `org:${m.orgId}`, name: m.name, email: m.email, role: m.role, isYou: m.isYou, status: m.status, twoFactor: m.twoFactor, all: m.accessAll, level: dir.node(`member:${m.id}`).level,
      access: Object.fromEntries(Object.entries(m.access).map(([c, p]) => [`collection:${c}`, p])) })),
    orgs: dir.catalog.orgs.map((o: any) => ({ id: `org:${o.id}`, name: dir.node(`org:${o.id}`).name, collections: dir.catalog.collections.filter((c: any) => c.orgId === o.id).map((c: any) => `collection:${c.id}`) })),
    places: dir.contributions.flatMap((c: any) => [c.root, ...c.nodes]).map((x: any) => dir.node(x.id)).map((n: any) => ({ id: n.id, title: n.rowName ?? n.name, sub: n.sub ?? null, level: n.level, word: n.short ?? n.why ?? null, cluster: n.result?.group === ResultGroup.Clusters, mono: !!n.mono })),
    lines: dir.links().map((l: any) => ({ from: l.from, to: l.to, kind: l.kind, level: l.level ?? null, words: l.words, finding: l.finding ?? null })),
  };
}
const REASONS = await import(core + "model/reasons.ts");

/// mulberry32: the same numbers at every run.
let seed = 20261229;
const rnd = () => {
  seed = (seed + 0x6d2b79f5) | 0;
  let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
  t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
  return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
};
const pick = (n: number) => Math.floor(rnd() * n);

function layout(md: any, width: number, height: number) {
  const nodeW: Record<string, number> = Object.fromEntries(md.nodes.map((n: any) => [n.id, Math.round((40 + rnd() * 260) * 10) / 10]));
  const capW = md.lanes.map(() => 30 + pick(120));
  const lanes = md.lanes.length;
  const ys = L.placeVertical(md, height, T);
  const lw = L.laneWidths(md, new Map(Object.entries(nodeW)), capW);
  const over = L.overflow(lw, Math.max(T.minWidth, width) - T.padX * 2, T.minLaneGap);
  const fits = [L.firstFit(T)];
  for (let f = fits[0]; (f = L.nextFit(f, over, lanes, T.u)); ) fits.push(f);
  const lane = L.placeLanes(lw, width, T);
  const role = (l: number) => L.roleOf(l, lanes);
  const placed = new Map<string, any>(md.nodes.map((n: any) => [n.id, L.placeNode(role(n.lane), lane.x[n.lane], lw[n.lane], nodeW[n.id])]));
  const es = L.orient(md);
  const { lines, ports } = L.drawEdges(es, placed, ys);
  const nums = (d: string) => d.replace(/[MC]/g, "").split(/[ ,]/).map(Number);
  return {
    width, height, nodeW, capW, over, lane, laneW: lw, ports,
    fits: fits.map((f) => ({ ...f, paint: L.paintCap(f, T.u) })),
    ys: Object.fromEntries(ys), placed: Object.fromEntries(placed),
    capX: md.lanes.map((_: unknown, l: number) => L.captionX(role(l), lane.x[l], lw[l], capW[l], lane.width, T.padX)),
    lines: lines.map((l: any) => ({ L: l.edge.L, R: l.edge.R, curve: nums(l.d), mid: l.mid })),
    through: Object.fromEntries(md.nodes.map((n: any) => { const p = L.pathsThrough(es, n.id); return [n.id, { nodes: [...p.nodes].sort(), edges: [...p.edges].sort((a, b) => a - b) }]; })),
    chips: { none: L.chipEdges(es, null, null), ...Object.fromEntries(md.nodes.map((n: any) => [n.id, L.chipEdges(es, L.pathsThrough(es, n.id), n.id)])) },
  };
}

const graphs: any = {}, models: any[] = [];
const demo = new Directory(DEMO, demoContributions(), { now: DEMO_NOW, places: [] });
registerWords("ssh", words);
const real = new Directory(DEMO, [contributionOf("ssh", ssh, { words })], { now: DEMO_NOW, places: [] });
for (const [name, dir] of [["demo", demo], ["ssh", real]] as const) {
  graphs[name] = graphOf(dir);
  const refs = [...DEMO.items.filter((i: any) => dir.has(`item:${i.id}`) && !i.deleted).map((i: any) => ({ kind: "relations", anchor: `item:${i.id}` })), ...DEMO.orgs.map((o: any) => ({ kind: "access", anchor: `org:${o.id}` })), { kind: "topology", anchor: "plugin:ssh" }];
  for (const ref of name === "demo" ? refs : refs.filter((r) => r.kind === "topology" || r.anchor === "item:key-prod")) {
    const model = mapModel(dir, ref);
    models.push({ graph: name, ...ref, model, layout: layout(model, [720, 1100, 1600][pick(3)]!, [420, 760, 1000][pick(3)]!) });
  }
}
const random: any[] = [];
for (let i = 0; i < 40; i++) {
  const lanes = 1 + pick(5), n = 1 + pick(16);
  const nodes = Array.from({ length: n }, (_, k) => ({ id: `n${k}`, lane: pick(lanes) }));
  const edges = Array.from({ length: pick(24) }, () => ({ a: nodes[pick(n)]!, b: nodes[pick(n)]! })).filter((e) => e.a.lane !== e.b.lane).map((e) => ({ a: e.a.id, b: e.b.id, chip: rnd() < 0.3 }));
  const md = { nodes, edges, lanes: Array.from({ length: lanes }, () => ({ raw: "" })), pivot: pick(lanes) };
  random.push({ lanes, pivot: md.pivot, nodes, edges, layout: layout(md, 300 + pick(1500), 200 + pick(1000)) });
}
console.log(JSON.stringify({ tokens: T, graphs, models, random }));
