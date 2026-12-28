// The visual code: capsule, dot and ring, one gap between pieces, angles 0/45/90, one warm piece: the secret.
export const INK = "#051230", WARM = "#eeb480", SOFT = "#e9ebf1", MID = "#b9c0d1";
const n = (v) => +v.toFixed(3);
export const cap = (x1, y1, x2, y2, w) => `<path d="M${n(x1)} ${n(y1)}L${n(x2)} ${n(y2)}" stroke-width="${w}" class="s"/>`;
export const dot = (x, y, r) => `<circle cx="${n(x)}" cy="${n(y)}" r="${r}"/>`;
export const ring = (x, y, r, hole) => `<path fill-rule="evenodd" d="M${n(x - r)} ${n(y)}a${r} ${r} 0 1 0 ${2 * r} 0a${r} ${r} 0 1 0 ${-2 * r} 0zM${n(x - hole)} ${n(y)}a${hole} ${hole} 0 1 0 ${2 * hole} 0a${hole} ${hole} 0 1 0 ${-2 * hole} 0z"/>`;
export const box = (x, y, w, h, r) => `<rect x="${x}" y="${y}" width="${w}" height="${h}" rx="${r}"/>`;
export const line = (d, w) => `<path d="${d}" stroke-width="${w}" class="l"/>`;
export const fill = (d) => `<path d="${d}"/>`;

let ids = 0;
/** Presentation attributes, not CSS: rsvg, Xcode and a page with a strict policy all read them. */
const paint = (body, colour) => `<g fill="${colour}">${body.replace(/class="s"/g, `fill="none" stroke="${colour}" stroke-linecap="round"`).replace(/class="l"/g, `fill="none" stroke="${colour}" stroke-linecap="round" stroke-linejoin="round"`)}</g>`;
export function draw({ base, cut = "", secret = "" }, { ink = INK, warm = WARM } = {}) {
  if (!cut) return paint(base, ink) + paint(secret, warm);
  const id = `c${++ids}`;
  return `<mask id="${id}" maskUnits="userSpaceOnUse" x="-4" y="-4" width="400" height="400"><rect x="-4" y="-4" width="400" height="400" fill="#fff"/>${paint(cut, "#000")}</mask><g mask="url(#${id})">${paint(base, ink)}</g>${paint(secret, warm)}`;
}
export const svg = (w, h, body, extra = "") => `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${w} ${h}"${extra}>${body}</svg>`;

/** Stem 8 by 24, ring 11 across, leg 8 thick at 45 degrees. The small cut opens the gap and the hole for 16 to 20px. */
export function mark(small = false) {
  const gap = small ? 1.7 : 1, w = small ? 7.4 : 8, R = 5.5, hole = small ? 2.7 : 2.5, H = 24, r = w / 2;
  const cx = w + gap + R, lx = w + gap + r, ly = R + Math.sqrt((R + gap + r) ** 2 - (cx - lx) ** 2), end = H - r;
  return { w: Math.max(cx + R, lx + (end - ly) + r), h: H, base: cap(r, r, r, end, w) + cap(lx, ly, lx + (end - ly), end, w), secret: ring(cx, R, R, hole) };
}
/** iOS corner: a superellipse, not an arc. */
export function tile(size, inset = 0) {
  const a = size / 2 - inset, c = size / 2, pts = [];
  for (let i = 0; i < 180; i++) { const t = (i / 180) * 2 * Math.PI, x = Math.cos(t), y = Math.sin(t); pts.push(`${n(c + a * Math.sign(x) * Math.abs(x) ** 0.4)} ${n(c + a * Math.sign(y) * Math.abs(y) ** 0.4)}`); }
  return `M${pts.join("L")}z`;
}

export const icons = {
  key: { base: ring(16, 8, 6, 2.4) + cap(10.6, 13.4, 4, 20, 3.8) + cap(5.6, 18.4, 8, 20.8, 3.2), secret: cap(12.6, 17.2, 13.2, 17.8, 3.2) },
  lock: { base: fill("M6 9.7V7.6a6 6 0 0 1 12 0v2.1h-3.4V7.6a2.6 2.6 0 0 0-5.2 0v2.1z") + box(2.8, 11, 18.4, 11.4, 4.8), secret: dot(12, 15.4, 2.1) + cap(12, 16, 12, 18.8, 1.9) },
  shield: { base: fill("M12 1.8c2.6 1.5 5 2.3 7.4 2.6 1 .1 1.6.8 1.6 1.8v5.4c0 4.6-3.4 8.3-9 10.8-5.6-2.5-9-6.2-9-10.8V6.2c0-1 .6-1.7 1.6-1.8C7 4.1 9.4 3.3 12 1.8z"), cut: cap(12, 0, 12, 24, 1.2) + dot(12, 11.6, 4.4), secret: dot(12, 11.6, 3.2) },
  passkey: { base: line("M4 17.6V13a8 8 0 0 1 16 0v3", 2.8) + line("M8 19.8V13a4 4 0 0 1 8 0v7.4", 2.8), cut: "", secret: cap(12, 13.4, 12, 20.6, 2.8) },
  login: { base: dot(12, 6.9, 4.9) + fill("M10.2 13h3.6a7.4 7.4 0 0 1 7.4 6.6 2.5 2.5 0 0 1-2.5 2.8H5.3a2.5 2.5 0 0 1-2.5-2.8A7.4 7.4 0 0 1 10.2 13z"), secret: dot(12, 17.8, 2.2) },
  card: { base: box(1.8, 4.2, 20.4, 15.6, 4.8), cut: cap(0, 9, 24, 9, 1.3), secret: dot(17, 15, 2.2) },
  note: { base: box(3.8, 1.8, 16.4, 20.4, 4.8), cut: cap(8, 7, 16, 7, 2) + cap(8, 17, 16, 17, 2), secret: cap(8, 12, 16, 12, 2.4) },
  identity: { base: box(1.8, 4.2, 20.4, 15.6, 4.8), cut: dot(7.8, 9.8, 2) + cap(6.6, 14.9, 9, 14.9, 2.8) + cap(14, 14.6, 17.8, 14.6, 2), secret: cap(14, 9.8, 17.8, 9.8, 2.4) },
  code: { base: ring(12, 12, 10.2, 6.6), secret: line("M12 8.4V12h3.2", 2.8) },
  folder: { base: box(1.8, 9.4, 20.4, 12, 4.4) + fill("M1.8 8.2V7a4.2 4.2 0 0 1 4.2-4.2h2.8c1.1 0 2.2.4 3 1.2l.7.7c.5.5 1.1.7 1.8.7H18a4.2 4.2 0 0 1 4.1 2.8z"), secret: dot(17, 15.4, 2.2) },
  all: { base: `<path d="M12 3.2L19.4 6.9 12 10.6 4.6 6.9z"  stroke-width="3" class="f"/>` + line("M3.6 15.8L12 20.4l8.4-4.6", 2.8), secret: line("M3.6 11.4L12 16l8.4-4.6", 2.8) },
  file: { base: `<g transform="rotate(45 12 12)">${fill("M12 .6a5.8 5.8 0 0 1 5.8 5.8v9.2a5.8 5.8 0 0 1-11.6 0V6.4A5.8 5.8 0 0 1 12 .6zm0 3a2.8 2.8 0 0 0-2.8 2.8v9.2a2.8 2.8 0 0 0 5.6 0V6.4A2.8 2.8 0 0 0 12 3.6z")}${cap(20.4, 10, 20.4, 16.4, 2.6)}</g>`, secret: `<g transform="rotate(45 12 12)">${cap(12, 7.2, 12, 14.8, 2.6)}</g>` },
  trash: { base: cap(3.8, 6.6, 20.2, 6.6, 3.4) + cap(10, 2.5, 14, 2.5, 2.2) + cap(6.6, 11.5, 6.6, 20.3, 3.6) + cap(17.4, 11.5, 17.4, 20.3, 3.6), secret: cap(12, 11.5, 12, 20.3, 3.6) },
  favourite: { base: `<path d="M12 3.4l2.5 5.3 5.8.8-4.2 4.1 1 5.8-5.1-2.8-5.1 2.8 1-5.8L3.7 9.5l5.8-.8z"  stroke-width="3" class="f"/>`, secret: dot(12, 12.3, 2.9) },
  search: { base: ring(10.2, 10.2, 8.4, 5) + cap(18.2, 18.2, 20.2, 20.2, 3.8), secret: dot(10.2, 10.2, 2.6) },
  add: { base: cap(12, 3.6, 12, 6.7, 4.2) + cap(12, 17.3, 12, 20.4, 4.2) + cap(3.6, 12, 6.7, 12, 4.2) + cap(17.3, 12, 20.4, 12, 4.2), secret: dot(12, 12, 2.2) },
  settings: { base: cap(3.2, 5, 20.8, 5, 2.8) + cap(3.2, 12, 20.8, 12, 2.8) + cap(3.2, 19, 20.8, 19, 2.8), cut: dot(16, 5, 4.2) + dot(8, 12, 4.4) + dot(14, 19, 4.2), secret: dot(8, 12, 3.2), over: dot(16, 5, 3) + dot(14, 19, 3) },
  sync: { base: line("M3.9 10.4A8.2 8.2 0 0 1 18.6 7", 3.2) + line("M20.3 3.2v5.4h-5.4", 3.2) + line("M20.1 13.6A8.2 8.2 0 0 1 5.4 17", 3.2) + line("M3.7 20.8v-5.4h5.4", 3.2), secret: dot(12, 12, 2.5) },
  copy: { base: box(8, 1.8, 14.2, 14.2, 4.6), cut: box(0.6, 6.8, 16.6, 16.6, 5.8), secret: dot(8.9, 15.1, 2.4), over: box(1.8, 8, 14.2, 14.2, 4.6) },
  people: { base: dot(4.6, 10, 2.8) + dot(19.4, 10, 2.8) + fill("M4 14h2v7H2.6A1.8 1.8 0 0 1 .8 19.2V17.2A3.2 3.2 0 0 1 4 14zM20 14h-2v7h3.4a1.8 1.8 0 0 0 1.8-1.8V17.2A3.2 3.2 0 0 0 20 14z"), cut: box(5, 11.4, 14, 12, 6), over: fill("M11 12.6h2a4.8 4.8 0 0 1 4.8 4.8v2a2 2 0 0 1-2 2H8.2a2 2 0 0 1-2-2v-2a4.8 4.8 0 0 1 4.8-4.8z"), secret: dot(12, 7, 4.2) },
  server: { base: box(1.8, 3.2, 20.4, 8.2, 4.1) + box(1.8, 12.6, 20.4, 8.2, 4.1), cut: dot(13, 7.3, 1.4) + dot(13, 16.7, 1.4) + dot(17.4, 16.7, 1.4), secret: dot(17.4, 7.3, 1.8) },
  terminal: { base: box(1.8, 3, 20.4, 18, 5), cut: line("M6.8 8.6L10.2 12l-3.4 3.4", 2.4), secret: cap(13.4, 15.4, 17, 15.4, 2.4) },
  show: { base: fill("M1.7 12.9a1.9 1.9 0 0 1 0-1.8C4.2 7 7.8 4.6 12 4.6s7.8 2.4 10.3 6.5c.3.6.3 1.2 0 1.8C19.8 17 16.2 19.4 12 19.4S4.2 17 1.7 12.9z"), cut: dot(12, 12, 4.8), secret: dot(12, 12, 3.4) },
  bell: { base: dot(12, 3, 1.9) + fill("M4.8 14.2V10.8a7.2 7.2 0 0 1 14.4 0v3.4z") + cap(3.8, 15.6, 20.2, 15.6, 3.2), secret: fill("M8.6 18.6h6.8a3.4 3.4 0 0 1-6.8 0z") },
};
export function icon(name, colours = {}) {
  const { ink = INK, warm = WARM } = colours, i = icons[name];
  const body = (s) => s.replace(/class="f"/g, `stroke="${ink}" stroke-linejoin="round"`);
  return draw({ base: body(i.base), cut: i.cut }, { ink, warm }) + (i.over ? paint(i.over, ink) : "") + paint(i.secret, warm);
}
