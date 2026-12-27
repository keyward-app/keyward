// The window's icons by name: one set of filled shapes in the colour of the
// text, from the icon font. The font, its glyphs and icons.css are built in
// keyward-server, web/app/icons, and copied here as they are.
import "./icons/icons.css";
import { ICONS as BASE, MORE } from "./icons/glyphs";
import { Shape } from "../map/types";

const GLYPHS = {
  vault: BASE.LockSquare,
  person: BASE.Person,
  org: MORE.Building,
  folder: BASE.Folder,
  stack: BASE.SquareLayers3d,
  people: MORE.UserGroup,
  policy: BASE.DocText,
  pulse: MORE.WaveSquare,
  terminal: BASE.Terminal,
  cube: MORE.Cube,
  server: BASE.Server,
  login: BASE.Globe,
  card: BASE.Creditcard,
  note: BASE.DocText,
  identity: BASE.PersonTextRectangle,
  key: BASE.Key,
  chev: BASE.ChevronRight,
  back: BASE.ChevronLeft,
  up: MORE.ChevronUp,
  down: MORE.ChevronDown,
  fwd: BASE.ChevronRight,
  search: BASE.Magnifyingglass,
  filter: MORE.Filter,
  lock: BASE.Lock,
  copy: BASE.DocOnDoc,
  ext: BASE.ArrowUpRight,
  moon: MORE.Moon,
  sun: MORE.Sun,
  edit: BASE.Pencil,
  more: BASE.Ellipsis,
  eye: BASE.Eye,
  check: BASE.Checkmark,
  refresh: BASE.ArrowClockwise,
  plus: BASE.Plus,
  logout: BASE.RectanglePortraitArrowRight,
  settings: BASE.Gear,
  shield: BASE.CheckmarkShield,
  window: MORE.WindowMaximize,
  undo: BASE.ArrowUturnBackward,
  dice: MORE.Dice,
  tune: BASE.SliderHorizontal3,
  mail: MORE.Envelope,
  hash: MORE.Hashtag,
  clock: BASE.Clock,
  info: MORE.CircleInfo,
  user2: BASE.PersonBadgePlus,
  map: MORE.Map,
  close: BASE.Xmark,
  verb: BASE.Terminal,
  mark: MORE.BookmarkPlus,
  markOn: MORE.Bookmark,
  finger: BASE.KeyRadiowaves,
  lang: MORE.Language,
  trash: BASE.Trash,
  merge: MORE.CodeMerge,
  state: BASE.ExclamationmarkCircleFill,
  // The plugins' declared screens name these (keyward-ui's vocabulary).
  bolt: MORE.Bolt,
  chevron: BASE.ChevronRight,
  cluster: MORE.CircleNodes,
  code: MORE.Code,
  desktop: BASE.Desktop,
  grid: MORE.TableCellsLarge,
  layers: BASE.SquareLayers3d,
  logs: MORE.AlignLeft,
  "shield-check": BASE.CheckmarkShield,
  sync: BASE.ArrowTriangle2Circlepath,
  pod: MORE.Cube,
  database: MORE.Database,
  plug: MORE.Plug,
  globe: BASE.Globe,
  sliders: BASE.SliderHorizontal3,
  link: BASE.Link,
  warn: MORE.TriangleExclamation,
} as const;
export type IconName = keyof typeof GLYPHS;
export const ICONS: ReadonlySet<string> = new Set(Object.keys(GLYPHS));

export function isIcon(name: string): name is IconName {
  return ICONS.has(name);
}

/// An icon by name. A name the set does not have is an error, not a blank.
export function Icon({ name, className }: { name: string; className?: string }) {
  if (!isIcon(name)) throw new Error(`no icon "${name}"`);
  return <span className={`icon${className ? " " + className : ""}`} data-glyph={GLYPHS[name]} aria-hidden="true" />;
}

/// A map point's outline by type; the state's mark sits inside it.
const SHAPES: Record<Shape, string> = {
  [Shape.Login]: '<circle cx="8" cy="8" r="6.75"/>',
  [Shape.Card]: '<rect x="1" y="2.5" width="14" height="11" rx="2.5"/>',
  [Shape.Note]: '<path d="M2.5 1.25h7.25l3.75 3.75v9.75h-11z"/>',
  [Shape.Identity]: '<path d="M8 .9 15.1 8 8 15.1.9 8z"/>',
  [Shape.Ssh]: '<path d="m8 .9 6.4 3.6v7L8 15.1l-6.4-3.6v-7z"/>',
  [Shape.Host]: '<rect x="1.25" y="1.25" width="13.5" height="13.5" rx="3"/>',
  [Shape.Cluster]: '<path d="M5 1.25h6L14.75 5v6L11 14.75H5L1.25 11V5z"/>',
  [Shape.Coll]: '<path d="M1.25 4.5h13.5v10.25H1.25z"/><path d="M3.5 1.25h9"/>',
  [Shape.Folder]: '<path d="M1.25 3.5c0-.6.4-1 1-1h4l1.5 1.5h6c.6 0 1 .4 1 1v8.25c0 .6-.4 1-1 1H2.25c-.6 0-1-.4-1-1z"/>',
};
export function ShapeSvg({ shape }: { shape: Shape }) {
  return <svg viewBox="0 0 16 16" aria-hidden="true" dangerouslySetInnerHTML={{ __html: SHAPES[shape] }} />;
}
