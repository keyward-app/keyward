# keyward design system

Fixed from the passkey chooser (`extension/chromium/chooser.css`), the first
surface built this way. The web UI (`keyward-server/web`) adopts it next, the
macOS app after that. Tokens live in `ui/tokens.css`; this file says what they
mean and what is not allowed.

## 1. One colour family

Everything accented is blue around 212°. Nothing teal, green, purple or
orange — not for success, not for a warning, not for a brand mark. A state
that needs to stand out uses **opacity and weight**, not a second hue. The
only exception is danger (`--rose`), and it only ever carries an error line.

| Token | Dark | Light | For |
|---|---|---|---|
| `--blue` | `#2f7bf6` | `#1f6feb` | the one primary action, the chosen row |
| `--blue-hi` | `#4d90ff` | `#3b82f6` | its hover |
| `--on-blue` | `#ffffff` | `#ffffff` | ink on the accent |
| `--sky` | `#7fb0ff` | `#1a65e0` | the site name, a monogram, a live dot |
| `--rose` | `#ff6b7a` | `#d93c4a` | error text only |

Pale washed-out tints are rejected: a blue at 6% on white is invisible, use
12–14% and let opacity do the rest.

## 2. Ink is one colour at many strengths

One `--text` per scheme; hierarchy comes from `opacity`, never from a
different grey. Measured floors (this is a security dialog — below these it
failed review):

| Role | Opacity | Size |
|---|---|---|
| title, chosen row | 1 | 22/28 600, 15/22 600 |
| body, second line of a row | 0.68–0.72 | 13/18 400 |
| group label | 0.55 | 12/16 600 uppercase, 0.06em |
| an unchosen row, as a whole | 0.82 | — |
| the way out of the flow | 0.85 | 14/20 400 |

A whole row dims as one element; never dim only its second line.

## 3. Type

IBM Plex Sans, subset and embedded (latin + cyrillic, 400/600 only).
`"SF Mono", ui-monospace, monospace` for anything a person reads out loud
(pairing words), at weight 500 so it never outweighs the title.

Scale, 4-px grid: `12/16 · 13/18 · 15/22 · 17/24 · 22/28`. Steps are at least
1.2×; 14 next to 15 reads as a glitch, so a demotion changes the **weight**
(600 → 400), not one pixel of size. H1 carries `-0.015em` and
`text-wrap: balance`; RU strings run ~40% longer than EN, so every title must
survive two lines at 420px.

## 4. Material

A surface is glass over a ground, and a ground is a plain two-stop vertical
gradient plus two soft blue glows — nothing more ostentatious.

```
background: linear-gradient(to bottom, var(--glass-hi), var(--glass));
backdrop-filter: blur(24px) saturate(140%);
box-shadow:
  inset 0 0 0 1px var(--glass-edge),   /* the edge */
  inset 0 1px 0 var(--glass-shine),    /* the lit top */
  inset 0 -1px 0 rgb(0 0 0 / 0.25),    /* the floor */
  0 1px 1px rgb(0 0 0 / 0.14),
  0 24px 48px -28px var(--shadow);
```

In dark the glass is a **dark tint** (`rgb(16 22 36 / 0.55)`), not white at
low alpha: white milk over a dark ground turns everything grey.

Rules: no box inside a box. A group of rows is **one** glass surface split by
inset hairlines (`left: 56px`), not a stack of cards. Chips, words and
monograms get a tint, never their own border. Radii: 16 surface, 12 button,
50% monogram — three values, not one pill for everything.

## 5. Light and dark are the same product

Every surface, disc and chip must be visible in both. The failure mode found
in review: white-on-white tints that vanish in light mode while dark mode
shows a disc. Each tint token therefore has an explicit value per scheme
(`--avatar`, `--glass*`, `--glow*`), and the accent keeps its perceived
weight across modes rather than lightening with the background.

## 6. Focus and press — no rings

`:focus, :focus-visible { outline: none }` globally. Focus shows as the same
fill hover gives; a row's focus **is** its selection (arrow keys move and
select). Everything pressable reacts: `:active { transform: scale(0.98) }`,
160 ms `ease-out`, specific properties only — never `transition: all`.

## 7. Motion

Nothing appears from nothing: enter at `opacity 0, translateY(4–6px)` on
`cubic-bezier(0.2, 0.8, 0.2, 1)`, 220–320 ms. List rows stagger 45 ms by
index. One state animates per moment (a waiting fingerprint breathes, a
pairing dot blinks); everything sits under
`@media (prefers-reduced-motion: reduce)`, which kills animation and
transition alike.

## 8. Layout

A sheet is as tall as its content — the window resizes to fit rather than
leaving the action in an empty field. One primary action, full width, at the
bottom, above a hairline that fades at both ends. The secondary way out is
plain text with a chevron, never a second button. An error scrolls itself
into view.

## 9. Checks before shipping a surface

- [ ] One hue family; no second accent crept in for "success" or "warning"
- [ ] Dimmed text at or above the opacity floors in §2
- [ ] No box in a box; one surface per group
- [ ] Rendered in **both** schemes; every disc, chip and edge visible in both
- [ ] No outline anywhere; focus and hover share one treatment
- [ ] Worst data: 60-char email, missing name, 20 rows, RU strings
- [ ] Reduced motion kills every animation
