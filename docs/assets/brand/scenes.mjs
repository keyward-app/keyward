import { cap, dot, ring, box, line, fill, draw, icons, INK, WARM, MID } from "./parts.mjs";
// 240 by 160, floor at 140. Quiet pieces are MID, the secret is the only warm one.
const floor = (x1 = 46, x2 = 194) => cap(x1, 145, x2, 145, 7);
const row = (a, f) => a.map(f).join("");
const stones = () => { let s = ""; for (let i = 0; i < 6; i++) { const a = (Math.PI * (i + .5)) / 6, d = .13, R = 57; const p = (t) => [120 - R * Math.cos(t), 76 - R * Math.sin(t)]; const [x1, y1] = p(a - d), [x2, y2] = p(a + d); s += line(`M${x1.toFixed(2)} ${y1.toFixed(2)}A${R} ${R} 0 0 1 ${x2.toFixed(2)} ${y2.toFixed(2)}`, 13); } return s + row([63, 177], (x) => cap(x, 89, x, 100, 13) + cap(x, 120, x, 131, 13)); };
export const scenes = {
  locked: { base: stones() + fill("M78 137.5V76a42 42 0 0 1 84 0v61.5z"), cut: cap(120, 20, 120, 150, 3) + dot(120, 88, 17), secret: ring(120, 88, 14, 6), quiet: floor(52, 188) },
  empty: { base: cap(62, 127, 98, 127, 25) + cap(148, 88, 180, 120, 25) + cap(76, 98, 76, 98, 25), secret: ring(125.5, 122.5, 17, 7.4), quiet: floor(32, 208) },
  guarded: { base: row([-4, -3, -2, -1, 0, 1, 2, 3, 4], (i) => cap(120 + i * 19, 72 + Math.abs(i) * 8, 120 + i * 19, 130, 16)), secret: ring(120, 56, 40, 16), hide: row([-4, -3, -2, -1, 0, 1, 2, 3, 4], (i) => cap(120 + i * 19, 72 + Math.abs(i) * 8, 120 + i * 19, 134, 22)), quiet: floor(32, 208) },
  offline: { base: cap(34, 80, 74, 80, 17) + cap(166, 80, 206, 80, 17) + cap(108, 52, 100, 44, 9) + cap(132, 52, 140, 44, 9) + cap(108, 108, 100, 116, 9) + cap(132, 108, 140, 116, 9), secret: ring(120, 80, 15, 6.5), quiet: "" },
  phrase: { base: row([...Array(24).keys()].filter((i) => i !== 15), (i) => cap(52 + (i % 4) * 41, 32 + Math.floor(i / 4) * 19, 65 + (i % 4) * 41, 32 + Math.floor(i / 4) * 19, 13)), secret: cap(175, 89, 188, 89, 13), quiet: "" },
  nothing: { base: ring(110, 70, 42, 26) + cap(153, 113, 169, 129, 17), secret: "", quiet: cap(102, 70, 118, 70, 7) },
  done: { base: cap(84, 86, 106, 108, 22) + cap(129.5, 101, 176, 54.5, 22), secret: ring(120, 52, 17, 7.4), quiet: floor() },
};
let id = 0;
export function scene(name, { ink = INK, warm = WARM, mid = MID } = {}) {
  const s = scenes[name], paint = (b, c) => draw({ base: b }, { ink: c });
  const hidden = s.hide ? `<mask id="h${++id}" maskUnits="userSpaceOnUse" x="0" y="0" width="240" height="160"><rect width="240" height="160" fill="#fff"/>${paint(s.hide, "#000")}</mask><g mask="url(#h${id})">${paint(s.secret, warm)}</g>` : paint(s.secret, warm);
  return (s.quiet ? paint(s.quiet, mid) : "") + hidden + draw({ base: s.base, cut: s.cut }, { ink });
}
/** One repeat, 96 by 96, edge pieces drawn on both sides. */
export function pattern({ ink = INK, warm = WARM } = {}) {
  const c = 24, P = [];
  const put = (gx, gy, kind) => { const x = gx * c + 12, y = gy * c + 12; for (const dx of [-96, 0, 96]) for (const dy of [-96, 0, 96]) { const X = x + dx, Y = y + dy; if (X < -50 || X > 146 || Y < -50 || Y > 146) continue; P.push(kind === "o" ? draw({ base: "", secret: ring(X, Y, 10.5, 4.6) }, { warm }) : draw({ base: kind === "v" ? cap(X, Y, X, Y + c, 17) : kind === "h" ? cap(X, Y, X + c, Y, 17) : kind === "d" ? cap(X + 1.5, Y + 1.5, X + c - 1.5, Y + c - 1.5, 17) : cap(X, Y, X, Y, 11) }, { ink })); } };
  put(0, 0, "v"); put(1, 0, "o"); put(2, 0, "h"); put(1, 1, "d"); put(3, 1, "v"); put(0, 2, "o"); put(2, 1, "."); put(1, 2, "."); put(0, 3, "h"); put(2, 3, "o"); put(3, 3, "."); 
  return P.join("");
}
