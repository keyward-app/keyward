"""The brands of the web client to the iOS app: glyphs to Assets.xcassets/Brands, the table to BrandTable.swift.

    uv run --with fonttools --with brotli python ios/brands.py <keyward-server>

Colours, domains and drawings are changed there: web/app/src/ui/brandColours.ts, src/lib/brands.ts and icons/*.txt.
A sign of several colours is a symbol for each, laid one on another by the frames in the table.
"""
import json
import re
import shutil
import sys
from pathlib import Path

from fontTools.pens.boundsPen import BoundsPen
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont

HERE = Path(__file__).resolve().parent
WEB = Path(sys.argv[1]) / "web/app/src"
ASSETS = HERE / "Resources/Assets.xcassets"
TABLE = HERE / "KeywardKit/Sources/KeywardKit/Vault/BrandTable.swift"
EM = 640
WHOLE = 640 / 512  # a disc of the font to the edges of the icon

fonts = [TTFont(WEB / f"ui/icons/{name}.woff2") for name in ("brands", "sites")]
tables = (WEB / "ui/icons/glyphs.ts").read_text()
colours = (WEB / "ui/brandColours.ts").read_text().split("BRAND_COLOURS")[1]
rules = (WEB / "lib/brands.ts").read_text().split("const DOMAINS")[1]


def signs(text):
    return [int(code, 16) for code in re.findall(r"\\u([0-9a-f]{4})", text)]


def block(name):
    return re.search(rf"export const {name}\b.*?\{{\n(.*?)\n\}}", tables, re.S)[1]


glyphs = {name: signs(code)[0] for part in ("BRANDS", "SITES") for name, code in re.findall(r"(\w+): (\"\\u\w+\")", block(part))}
layers = {name: signs(codes) for name, codes in re.findall(r"\[\w+\.(\w+)\]: (\".*?\")", block("LAYERS"))}
shares = {name: float(share) for name, share in re.findall(r"\[\w+\.(\w+)\]: ([\d.]+)", block("ON_TILE"))}
cards = signs(re.search(r"export const CARDS = (.*)", tables)[1])
names = {name: text for name, text in re.findall(r"\[\w+\.(\w+), \"([^\"]+)\"\]", rules.split("const NAMES")[1])}
rules = rules.split("const NAMES")[0]
domains = {name: text for name, text in re.findall(r"\[\w+\.(\w+), \"([^\"]+)\"\]", rules)}


def paint(text):
    return {"TEXT": ".text", "PLATE": ".plate"}.get(text) or f".rgb(0x{text.strip(chr(34))[1:].upper()})"


def ink(colour):
    """White, or black on a light colour, by its lightness in OKLab, as in ui.css."""
    r, g, b = ((v / 12.92 if v <= .04045 else ((v + .055) / 1.055) ** 2.4) for v in (int(colour[i:i + 2], 16) / 255 for i in (0, 2, 4)))
    l, m, s = (.4122 * r + .5363 * g + .0815 * b) ** (1 / 3), (.2119 * r + .6807 * g + .1074 * b) ** (1 / 3), (.0883 * r + .2817 * g + .6299 * b) ** (1 / 3)
    return "FFFFFF" if .2105 * l + .7936 * m - .0041 * s < .75 else "121212"


def drawn(code):
    font = next(f for f in fonts if code in f.getBestCmap())
    return font.getGlyphSet(), font.getBestCmap()[code]


def symbol(code):
    """Apple's template with the one scale a picture is drawn from. The margins are the edges of the sign."""
    glyphset, name = drawn(code)
    box = BoundsPen(glyphset)
    glyphset[name].draw(box)
    l, b, r, t = box.bounds
    size, base, cap = 4.9 * 24 / EM, 1126, 1126 - 70.46
    pen = SVGPathPen(glyphset, ntos=lambda v: f"{v:.2f}".rstrip("0").rstrip("."))
    glyphset[name].draw(TransformPen(pen, (size, 0, 0, -size, 1400 - (l + r) / 2 * size, (base + cap) / 2 + (b + t) / 2 * size)))
    half = (r - l) / 2 * size
    guides = "".join(f'<line id="{line}-{scale}" x1="263" x2="3036" y1="{y:.2f}" y2="{y:.2f}"/>' for scale, at in (("S", 696), ("M", base), ("L", 1556)) for line, y in (("Baseline", at), ("Capline", at - 70.46)))
    guides += "".join(f'<line id="{side}-margin-Regular-M" x1="{x:.2f}" x2="{x:.2f}" y1="{cap - 24.75:.2f}" y2="{base + 24.12:.2f}"/>' for side, x in (("left", 1400 - half), ("right", 1400 + half)))
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="3300" height="2200"><g id="Notes"><text id="template-version">Template v.3.0</text></g>'
            f'<g id="Guides">{guides}</g><g id="Symbols"><g id="Regular-M"><path d="{pen.getCommands()}"/></g></g></svg>\n')


def frame(code, share):
    glyphset, name = drawn(code)
    box = BoundsPen(glyphset)
    glyphset[name].draw(box)
    l, b, r, t = (v / EM for v in box.bounds)
    return ", ".join(f"{v:.4f}".rstrip("0").rstrip(".") for v in (.5 + (l - .5) * share, .5 + (.5 - t) * share, (r - l) * share, (t - b) * share))


out = ASSETS / "Brands"
shutil.rmtree(out, ignore_errors=True)
info = {"author": "xcode", "version": 1}
lines = []
for name, code in glyphs.items():
    found = re.search(rf"^  {name}: (.+),$", colours, re.M)
    if not found and name != "Rupay":
        continue
    text = found[1] if found else "TEXT"
    chosen = re.search(r'ink: "#(\w+)"', text)
    colour = re.search(r'colour: ("#\w+")', text)[1] if chosen else text
    painted = re.findall(r'"#\w+"|TEXT|PLATE', colour)
    card, several = code in cards, layers.get(name)
    alone = several or painted == ["TEXT"]
    share = shares[name] if several or card or not alone else WHOLE
    look = "card" if card and not several else "sign" if alone else "disc"
    ident, parts = name.lower(), []
    for i, one in enumerate(several or [code]):
        # The systems of cards are among the icons of the app already.
        file = f"card.{ident}" if (ASSETS / f"Icons/card.{ident}.symbolset").exists() and not several else f"brand.{ident}" + (f".{i}" if len(several or []) > 1 else "")
        if file.startswith("brand."):
            home = out / f"{file}.symbolset"
            home.mkdir(parents=True)
            (home / "icon.svg").write_text(symbol(one))
            (home / "Contents.json").write_text(json.dumps({"info": info, "symbols": [{"filename": "icon.svg", "idiom": "universal"}]}, indent=2) + "\n")
        parts.append(f'.init("{file}", {paint(painted[i])}, {frame(one, share)})')
    seen = ""
    if look != "sign":
        shade = ".paper" if painted == ["TEXT"] else f".rgb(0x{(chosen[1] * (6 // len(chosen[1])) if chosen else ink(painted[0][2:-1])).upper()})"
        seen = f", ink: {shade}, share: {share:g}"
    places = f', domains: "{domains[name]}"' if name in domains else ""
    if name in names:
        places += f', names: "{names[name]}"'
    lines.append(f'        Brand("{ident}", .{look}, [{", ".join(parts)}]{seen}{places}),')
(out / "Contents.json").write_text(json.dumps({"info": info}, indent=2) + "\n")
TABLE.write_text("// Made by ios/brands.py from the web client: change it there.\nextension Brand {\n    static let all: [Brand] = [\n" + "\n".join(lines) + "\n    ]\n}\n")
print(len(lines), "brands,", len(list(out.glob("*.symbolset"))), "symbols")
missing = domains.keys() - {n for n in glyphs if re.search(rf"^  {n}: ", colours, re.M)}
if missing:
    sys.exit(f"no colour: {missing}")
