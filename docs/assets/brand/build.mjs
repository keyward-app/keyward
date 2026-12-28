// node build.mjs [out]: every logo, scene and banner from parts.mjs, and the copies the apps ship. rsvg-convert makes the PNGs.
import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { execFileSync } from "node:child_process";
import { dirname, join } from "node:path";
import { mark, tile, draw, svg, ring, INK, WARM, SOFT } from "./parts.mjs";
import { scene, scenes, pattern } from "./scenes.mjs";
import { word } from "./word.mjs";

const at = (x, y, k, body) => `<g transform="translate(${+x.toFixed(3)} ${+y.toFixed(3)}) scale(${+k.toFixed(5)})">${body}</g>`;
export const LIGHT = { ink: INK, warm: WARM }, DARK = { ink: "#fff", warm: WARM };
export const logo = (h, colours = LIGHT, small = false) => { const m = mark(small); return svg(+m.w.toFixed(3), m.h, draw(m, colours), ` height="${h}"`); };
/** The word stands on the foot of the mark; its x-height is the top of the leg. */
const wordAt = (x, base, size, ink) => at(x, base, size / 1000, `<path fill="${ink}" d="${word.d}"/>`);
export const lockup = (colours = LIGHT) => { const m = mark(); return svg(+(m.w + 6 + word.w * .0248).toFixed(2), 30, at(0, 0, 1, draw(m, colours)) + wordAt(m.w + 5.4, 21, 24.8, colours.ink)); };
export const stacked = (colours = LIGHT) => { const m = mark(), w = word.w * .0146; return svg(+w.toFixed(2), 42, at((w - m.w) / 2, 0, 1, draw(m, colours)) + wordAt(0, 38, 14.6, colours.ink)); };
/** kind: how the ground is cut. `share` is the height of the mark against the ground. */
export function app({ size = 1024, ground = INK, colours = DARK, shape = "tile", inset = 0, share = .56, small = false }) {
  const m = mark(small), k = ((size - inset * 2) * share) / m.h, full = shape === "square";
  const back = ground ? (full ? `<rect width="${size}" height="${size}" fill="${ground}"/>` : `<path fill="${ground}" d="${tile(size, inset)}"/>`) : "";
  return svg(size, size, back + at((size - m.w * k) / 2, (size - m.h * k) / 2, k, draw(m, colours)));
}
/** The big mark runs off the bottom edge; the ring is always whole. */
export function crop(w, h, { ground = INK, colours = DARK, k = w / 42, x = w * .5, y = h * .14 } = {}) {
  const m = mark(), s = w * .092;
  return svg(w, h, `<rect width="${w}" height="${h}" fill="${ground}"/>` + at(x, y, k, draw(m, colours)) + wordAt(w * .06, h * .5 + s * .27, s, colours.ink));
}
export const favicon = () => { const m = mark(true), k = 30 / m.h; return svg(32, 32, `<style>g{--i:${INK}}@media(prefers-color-scheme:dark){g{--i:#fff}}</style>` + at((32 - m.w * k) / 2, 1, k, draw(m, { ink: "var(--i)", warm: WARM }))); };
export const apps = {
  "ios-light": app({ shape: "square" }),
  "ios-dark": app({ shape: "square", ground: "#02060f", colours: { ink: "#dfe4f0", warm: WARM } }),
  "ios-tinted": app({ shape: "square", ground: "#000", colours: { ink: "#8f8f8f", warm: "#fff" } }),
  macos: app({ inset: 100 }), "macos-small": app({ inset: 64, share: .64, small: true }),
  "web-app": app({ shape: "square", ground: WARM, colours: { ink: INK, warm: "#fff" }, share: .5 }),
  extension: app({ size: 128, share: .64, small: true }),
  avatar: app({ size: 512, shape: "square", ground: SOFT, colours: LIGHT, share: .6 }),
};
export const tray = () => { const m = mark(true), k = 38 / m.h; return svg(44, 44, at((44 - m.w * k) / 2, 3, k, draw(m, { ink: "#000", warm: "#000" }))); };
export const files = () => ({
  "logo/mark.svg": logo(24), "logo/mark-dark.svg": logo(24, DARK), "logo/mark-small.svg": logo(24, LIGHT, true), "logo/mark-mono.svg": logo(24, { ink: "#000", warm: "#000" }),
  "logo/lockup.svg": lockup(), "logo/lockup-dark.svg": lockup(DARK), "logo/stacked.svg": stacked(), "logo/stacked-dark.svg": stacked(DARK),
  ...Object.fromEntries(Object.entries(apps).map(([k, v]) => [`app/${k}.svg`, v])), "app/favicon.svg": favicon(), "app/tray.svg": tray(),
  ...Object.fromEntries(Object.keys(scenes).flatMap((k) => [[`scenes/${k}.svg`, svg(240, 160, scene(k))], [`scenes/${k}-dark.svg`, svg(240, 160, scene(k, { ink: "#dfe4f0", mid: "#2b3654" }))]])),
  "pattern/pattern.svg": svg(96, 96, pattern()), "pattern/pattern-dark.svg": svg(96, 96, pattern(DARK)),
  "banner/social.svg": crop(1200, 630), "banner/store.svg": crop(440, 280), "banner/github.svg": crop(1280, 640, { ground: WARM, colours: { ink: INK, warm: "#fff" } }),
});
if (import.meta.filename === process.argv[1]) {
  const out = process.argv[2] ?? import.meta.dirname, all = files();
  for (const [name, body] of Object.entries(all)) { const f = join(out, name); mkdirSync(dirname(f), { recursive: true }); writeFileSync(f, body); }
  const png = (from, w, to) => { const f = join(out, "png", to); mkdirSync(dirname(f), { recursive: true }); execFileSync("rsvg-convert", ["-w", String(w), join(out, from), "-o", f]); };
  for (const k of ["ios-light", "ios-dark", "ios-tinted", "macos"]) png(`app/${k}.svg`, 1024, `${k}.png`);
  for (const w of [180, 192, 512]) png("app/web-app.svg", w, `web-app-${w}.png`);
  for (const w of [16, 32, 48, 64, 128]) png("app/extension.svg", w, `extension-${w}.png`);
  png("app/tray.svg", 44, "tray.png"); png("app/avatar.svg", 512, "avatar.png");
  png("banner/social.svg", 1200, "social.png"); png("banner/store.svg", 440, "store.png"); png("banner/github.svg", 1280, "github.png");
  // Where the apps take them from.
  if (!process.argv[2]) {
    const root = join(out, "../../.."), put = (from, w, to) => execFileSync("rsvg-convert", ["-w", String(w), join(out, from), "-o", join(root, to)]);
    const mac = (w) => (w > 32 ? "app/macos.svg" : "app/macos-small.svg"), gui = "gui/src-tauri/icons", assets = "ios/Resources/Assets.xcassets";
    put(mac(32), 32, `${gui}/32x32.png`); put(mac(128), 128, `${gui}/128x128.png`); put(mac(256), 256, `${gui}/128x128@2x.png`); put("app/tray.svg", 44, `${gui}/tray.png`);
    const set = join(mkdtempSync(join(tmpdir(), "keyward-")), "icon.iconset"); mkdirSync(set);
    for (const w of [16, 32, 128, 256, 512]) for (const x of [1, 2]) execFileSync("rsvg-convert", ["-w", String(w * x), join(out, mac(w * x)), "-o", join(set, `icon_${w}x${w}${x > 1 ? "@2x" : ""}.png`)]);
    execFileSync("iconutil", ["-c", "icns", set, "-o", join(root, gui, "icon.icns")]);
    for (const w of [16, 32, 48, 64, 128]) put("app/extension.svg", w, `extension/chromium/icons/${w}.png`);
    for (const [k, to] of [["light", "icon"], ["dark", "dark"], ["tinted", "tinted"]]) put(`app/ios-${k}.svg`, 1024, `${assets}/AppIcon.appiconset/${to}.png`);
    for (const k of ["mark", "mark-dark"]) writeFileSync(join(root, assets, `BrandMark.imageset/${k}.svg`), all[`logo/${k}.svg`]);
    put("app/extension.svg", 256, "website/images/keyward-mark.png"); put("banner/social.svg", 1200, "website/images/social.png");
  }
  console.log(Object.keys(all).length, "svg");
}
