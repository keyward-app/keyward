# Vault Desk — I-A Dense Ledger Spatial Specification

## 1. Purpose

This document specifies the default Inventory / Discovery presentation:
I-A Dense Ledger.

It defines spatial ownership, interaction geometry, row semantics, state
boundaries, and transitions from I-A. It does not define visual styling,
component implementation, or a new navigation architecture.

The user operates a large heterogeneous vault as an operational inventory.
The ledger supports scanning, filtering, comparison, set construction, quick
inspection, and explicit transitions to Object Workspace or Relationship
Exploration.

## 2. Canonical constraints

- Unlock opens Inventory in I-A Dense Ledger. There is no Home or dashboard.
- Global NavigationHistory contains cross-mode transitions only.
- I-A, I-B, and I-C are InventorySession-local revisions.
- Q-A Inline Peek is transient. It creates neither an InventorySession
  revision nor a NavigationEntry.
- Enter opens Object Workspace / O-B through Global Navigation.
- Relationship Exploration / R-B is entered through Global Navigation.
- I-A must not become `sidebar | list | inspector`.
- No persistent inspector exists in Inventory.
- Global Search remains a transient cross-mode resolver; it is not I-C.
- The common projection is stable across heterogeneous object types:
  Type, Primary label, Context, Ownership/sharing, Security state,
  Last used/updated, Relation count.

## 3. Viewport anatomy

### 3.1 Persistent global chrome

```text
[Vault identity] [Back] [Forward]             [Global Search] [Sync] [Lock]
```

Global chrome is one compact top strip. It contains only controls whose state
is cross-mode: active vault/account, Global Back/Forward, Global Search,
sync state/action, and lock state/action. Account/settings are contained in
the vault identity control.

Create is not permanently global. It belongs to the current Inventory scope
and appears in Inventory-local chrome.

Workspace tabs do not appear in I-A unless documents are already open. If
visible, the workspace tab strip is a compact conditional strip below global
chrome; it does not alter the ledger's ownership or create an inspector.

### 3.2 Inventory-local chrome

```text
Set identity | Presentation switch | Query | Filters/facets | Sort | Create
```

Inventory-local chrome has two compact rows at most:

1. **Set row**: active set identity, saved view, local presentation switch
   (`I-A`, `I-B`, `I-C`), and Create in current scope.
2. **Query row**: query, active facet/filter summary, sort/grouping controls.

When there is no active query/filter, the query row remains compact rather
than becoming a filter panel. Expanded filter construction belongs to I-C.

### 3.3 Ledger header and body

```text
Sticky column header
Scrollable dense ledger body
Conditional selection action strip
Transient inline peek inside body flow
```

- Column header is sticky within the Inventory body.
- Ledger body is the only normal scrolling surface in I-A.
- The selection action strip appears only when selection is non-empty.
- Quick Peek occupies temporary inline body space directly below its target
  row; it is not a panel attached to the viewport edge.

### 3.4 Spatial hierarchy

```text
Application window
├─ Global chrome                         fixed
├─ Optional workspace tab strip          fixed, conditional
└─ Inventory mode
   ├─ Inventory-local chrome             sticky inside mode
   ├─ Conditional selection strip        sticky inside mode, conditional
   ├─ Sticky column header                sticky inside ledger scroll root
   └─ Ledger body                         scroll owner
      ├─ dense object rows
      └─ optional Q-A inline peek row
```

No item-level toolbar is permanent. Actions appear through focus, selection,
Q-A, or full Object Workspace.

## 4. Geometry

### 4.1 Canonical viewport: 1440 × 900

| Region | Spatial relationship | Approximate geometry | Behavior |
| --- | --- | --- | --- |
| Global chrome | Window top edge | 44–52 px high; full width | Fixed |
| Workspace tabs | Below global chrome if documents exist | 32–36 px high | Fixed, conditional |
| Inventory-local chrome | Below global chrome/tabs | 68–84 px total | Sticky within Inventory mode |
| Selection strip | Below local chrome only if selection exists | 32–40 px high | Sticky, conditional |
| Ledger header | Below active chrome/selection strip | 28–32 px high | Sticky |
| Ledger body | Remaining width and height | About 1380 px × 700 px | Sole normal scroll owner |
| Q-A inline peek | Immediately after focused row | Full ledger content width; 48–80 px high | Transient, in-flow |

Canonical ledger horizontal margins are modest and symmetric. The ledger uses
available width rather than a narrow centered card-like container.

### 4.2 Column budget at 1440 px

```text
Selection  Type  Primary label          Context        Owner  Security  Used      Relations
24         38    300–420                210–280        96     96        96        72
```

`Primary label` receives flexible remaining width. `Context` may contain a
compact path summary such as `Project X / production`.

### 4.3 Minimum viable desktop size

The I-A minimum viable width is approximately 980 px.

Compression order:

1. Hide labels in infrequently used local controls; retain their triggers.
2. Compress `Last used/updated` to relative values.
3. Collapse `Ownership/sharing` to semantic compact text/signal with tooltip.
4. Collapse `Relation count` to a relation indicator plus count.
5. Allow `Context` to truncate to the most specific context plus overflow cue.
6. Preserve Type, Primary label, Security state, focused row, selection
   affordance, query, and Object Workspace entry.

At no width does I-A introduce a permanent generic sidebar or a persistent
detail region. Below minimum viable width, columns may be horizontally
scrollable inside the ledger body while Type, Primary label, and Security state
remain pinned.

### 4.4 Extremely wide desktop

Above approximately 1800 px:

- The ledger remains one operational surface, not a two-column card grid.
- Primary label grows only to a defined readable maximum.
- Surplus width is allocated to Context and optional user-enabled columns.
- The body does not gain a persistent inspector.

### 4.5 Resize ownership

- Column widths/order are user layout preferences.
- Current width compression is derived viewport state, not a navigation state.
- Row height remains density-controlled and is not enlarged to occupy space.

## 5. Dense Ledger anatomy

### 5.1 Row model

Each object has one compact row in the common projection.

```text
[selection] [type] [primary label] [context] [ownership] [security] [time] [relations]
```

| Field | Always visible | Representation |
| --- | --- | --- |
| Selection | Yes | Checkbox/selection mark, not focus indicator |
| Type | Yes | Compact type code/icon plus accessible type label |
| Primary label | Yes | Main stable object label |
| Context | Yes | Compact path/list summary; overflow is inspectable |
| Ownership/sharing | Yes | Personal/shared/team/organisation semantic label |
| Security state | Yes | Ordered semantic state; never color-only |
| Last used/updated | Yes | Relative timestamp; type determines used vs updated fallback |
| Relation count | Yes | Count plus relation affordance, never a mini graph |

### 5.2 Optional columns

Optional columns are user-configurable and type-neutral only:

- organisation;
- project/environment count;
- owner;
- created date;
- policy state;
- access-method count;
- source/import origin.

Type-specific data never becomes a mandatory global column. For example,
fingerprint, card expiry, SSID, DB host, licence seats and TOTP lifecycle are
available through Q-A or Object Workspace.

### 5.3 Compact signals

Security and operational signals use a stable priority order:

```text
Critical issue > Action needed > Warning > Healthy/normal > Unknown
```

Examples:

- reused secret;
- stale key/token;
- expiring card/licence/token;
- breached service;
- missing required access method;
- policy conflict;
- unavailable/unknown verification state.

Only the highest-priority state is always displayed in the Security column.
Additional states are exposed through Q-A or Object Workspace.

### 5.4 Relation indication

Relation count represents existence and scale, not topology.

```text
8 relations
```

Activating it enters Relationship Exploration / R-B through Global Navigation.
It does not expand a graph in the ledger.

### 5.5 Row height

| State | Expected height |
| --- | --- |
| Normal row | 32–40 px |
| Group header, if grouping is locally enabled | 28–32 px |
| Q-A target row plus inline peek | Row remains 32–40 px; peek adds 48–80 px below |
| Loading placeholder row | Same as normal row |

Rows remain compact at 20, 500, and 10,000+ objects. Large datasets rely on
virtualization, indexed filtering, and stable row geometry rather than taller
rows.

## 6. Selection/focus model

### 6.1 Distinct concepts

| Concept | Meaning | State owner |
| --- | --- | --- |
| Focused object | Keyboard/current-row target | Live I-A interaction state |
| Selected objects | Explicit multi-object set | Live I-A interaction state |
| Active working set | Current Inventory query/filter result | InventorySession revision |
| Hovered object | Pointer proximity only | Ephemeral pointer state |
| Quick Peek target | Focused object currently expanded by Q-A | Transient state |

Focus is singular. Selection may contain zero, one, or many objects. A focused
row is not implicitly selected. Hover never changes focus or selection.

### 6.2 Input semantics

| Input | Result |
| --- | --- |
| Click row body | Focus row and clear the current selection set |
| Click selection gutter | Toggle that row in selected set; focus moves to that row |
| Cmd/Ctrl-click row body | Toggle row in selected set; focus moves to that row |
| Shift-click row body or selection gutter | Select inclusive range from selection anchor; focus moves to clicked row |
| Double-click row body | Open focused object in Object Workspace / O-B |
| Cmd/Ctrl-double-click row body | Open focused object as pinned workspace document |
| Click relation count | Global Navigation to Relationship Exploration / R-B |
| Click transient peek disclosure on focused row | Open or dismiss Q-A Inline Peek |
| Arrow keys | Move focus only; preserve selected set |
| Shift+Arrow | Extend selection range from anchor; move focus |
| Enter | Global Navigation to Object Workspace / O-B for focused object |
| Cmd/Ctrl+Enter | Open focused object as pinned workspace document |
| Space | Open or retarget Q-A Inline Peek for focused object |
| Esc with Q-A | Dismiss Q-A only |
| Esc without Q-A | Clear ephemeral focus affordance first; selection/session state is not silently discarded |

### 6.3 Selection actions

When selection is non-empty, a conditional selection strip appears above the
ledger header.

```text
3 selected  [Review] [Tag] [Move] [Export metadata] [Send to Relations] [Clear]
```

The strip is scoped to actions valid for the selected object set. It does not
permanently consume space when there is no selection.

## 7. Q-A Inline Peek

### 7.1 Spatial decision

Q-A is inline expansion, not a side panel and not an anchored floating
surface.

```text
Normal row
└─ transient inline peek directly beneath the target row
```

It uses ledger content width, preserving all columns and adjacent rows. Rows
below move down; no content is occluded and no viewport-wide region resizes.

### 7.2 Peek content

Q-A contains only decision-making and immediate-use information:

- stable object label/type;
- context and ownership summary;
- primary security explanation;
- availability of immediate secret/action, never automatic secret reveal;
- relation summary;
- type-appropriate immediate actions;
- explicit `Open object` and `Explore relations` actions.

Examples:

```text
Login:       username, password availability, TOTP availability, risk reason
SSH key:     fingerprint availability, host count, rotation state
Card:        masked ending, expiry state, linked service count
Secure note: content availability, linked object count, review state
```

Q-A explicitly excludes:

- full edit forms;
- long note content;
- complete secret history;
- relation graph or relation workspace;
- multi-step remediation workflow;
- persistent tab/document state.

### 7.3 Keyboard behavior

```text
Space        open/retarget Q-A for focused row
Up/Down      move focus and retarget same Q-A surface
Enter        open focused object; dismiss Q-A
R            explore focused object relations; dismiss Q-A
Esc          dismiss Q-A; leave exact I-A state unchanged
```

Retargeting moves the inline peek under the newly focused row. It does not
change selection, query, InventorySession revision or Global
NavigationHistory.

### 7.4 Q-A retargeting and scroll compensation

When Q-A is open and `Up` or `Down` changes focus:

1. Record the current focused row's viewport `Y` position before layout.
2. Change live focus to the next/previous row.
3. Collapse the old inline peek and expand the new peek as one layout update.
4. Measure the new focused row's viewport `Y` position.
5. Adjust ledger `scrollTop` by the measured delta so the newly focused row
   returns to approximately the prior focused-row `Y` position.
6. Clamp only at the physical start/end of the ledger scroll range.

This compensation preserves keyboard scan rhythm. It does not write a local
revision, create a NavigationEntry, or change the selected set.

### 7.4 Scroll behavior

- Ledger body remains scroll owner.
- If the peek would extend below viewport, scroll just enough to reveal its
  immediate actions while retaining target-row context.
- Dismiss restores normal row geometry without changing logical scroll anchor.

## 8. InventorySession state ownership

### A. Semantic / local-history state

Each committed InventorySession revision stores immutable semantic values for:

```text
presentation: I-A | I-B | I-C
active set/query identity
query expression
filters/facets
sort specification
grouping specification
visible column set
active working set object IDs or derived-set reference
density setting
I-C query-composer state when presentation = I-C
```

Column widths/order are not revision payload unless a product decision requires
view-specific layouts. They are preferences by default.

Arrow movement, scrolling, hover, Q-A open/dismiss, and manual selection do
not create local-history revisions. A semantic change such as query, filter,
sort, grouping, presentation, working-set construction, or density change
creates a new immutable revision.

### B. Live interaction state

```text
focused object ID
selected object IDs
selection anchor
scroll anchor object ID + offset
hovered object
Q-A open/closed state
Q-A target
pointer position
text caret/focus inside query field
temporary resize drag
loading animation state
```

These values do not create a revision and are not themselves local-history
entries.

### C. Navigation checkpoint state

At every Global Navigation departure from Inventory, create an immutable
Inventory navigation checkpoint:

```text
semanticRevisionId
focused object ID
selected object IDs
selection anchor
scroll anchor object ID + offset
```

The resulting Global NavigationEntry references both the InventorySession
revision and this checkpoint. On Global Back, Inventory first activates the
immutable semantic revision, then restores the checkpoint into live interaction
state.

If a checkpoint object no longer exists, restore deterministically: remove
missing selected IDs, choose the nearest surviving focused object from the
saved scroll anchor, and restore the nearest valid scroll position.

### D. User preference / layout preference

```text
column widths
column order
hidden optional columns
preferred default density
default sort for new Inventory sessions
whether selection strip labels are condensed
```

Preferences survive sessions according to user settings policy. They are not
part of an individual Inventory revision unless explicitly promoted to a saved
view configuration.

## 9. Transition semantics

| Transition | Spatial affordance | Ownership |
| --- | --- | --- |
| I-A → O-B | Enter or explicit `Open object` | **GLOBAL NAV** |
| I-A → R-B | Relation count, `Explore relations`, or set action | **GLOBAL NAV** |
| I-A → I-B | Presentation switch in Inventory-local chrome | **LOCAL REVISION** |
| I-A → I-C | `Compose query` / advanced query action | **LOCAL REVISION** |
| I-A → Q-A | Space on focused object | **TRANSIENT** |

I-A → I-B and I-A → I-C create new immutable InventorySession revisions but
do not create Global NavigationEntries. I-A → O-B and I-A → R-B snapshot the
current InventorySession revision and the current immutable Inventory
navigation checkpoint in their NavigationEntry.

## 10. Responsive desktop behavior

### 10.1 Narrow desktop: approximately 980–1180 px

```text
Pinned: Type | Primary label | Security
Compress: Context | Ownership | Last used | Relation count
Overflow: optional columns in horizontal ledger scroll
```

- Global chrome stays compact.
- Inventory-local controls collapse labels before ledger columns collapse.
- Selection strip may use action overflow after its primary actions.
- Q-A remains inline and may summarize fewer secondary fields.
- No mobile layout or side navigation is introduced.

### 10.2 Canonical desktop: 1440 px

All common projection columns are visible without horizontal scrolling.

### 10.3 Extremely wide desktop: 1800 px and above

- Preserve compact row height.
- Allocate width to Context and enabled optional columns.
- Keep ledger a single dominant plane.
- Do not create a second pane, dashboard area, or permanent object preview.

## 11. Exceptional states

### Normal inventory

Dense rows, compact local chrome, no selection strip, no Q-A.

### Empty result

```text
Current query/filter returns no objects
[Clear query] [Adjust filters] [Compose query]
```

The result region remains part of Inventory; no generic empty-state dashboard
is introduced.

### Loading

- Keep column geometry and row count rhythm.
- Use compact placeholder rows at normal row height.
- Preserve prior session state where stale data is still available.

### Failed query/load

```text
Inventory result unavailable for current revision
[Retry] [Return to prior committed Inventory revision]
```

Query/filter state remains visible so the failure is attributable.

### 10,000+ result

- Virtualized rows.
- Server/index-backed query and sort.
- Stable focus and scroll anchor by object ID rather than row index.
- Range selection may use unloaded endpoints through result-set semantics.
- No changed navigation model.

### Focused object

Focused row has one clear non-selection focus indicator. It remains visible
while keyboard navigating and while Q-A is open.

### Multi-selection

Selection strip appears; focused row remains independently movable.

### Active Q-A

Only one Q-A target exists. Changing focus retargets it. Q-A is dismissed
before Global Back resolves.

## 12. Low-fi wireframes

### A. Default I-A

```text
1440 × 900
┌────────────────────────────────────────────────────────────────────────────┐
│ Vault ▾   ←  →                           Search ⌘K       Sync  Lock      │
├────────────────────────────────────────────────────────────────────────────┤
│ All credentials ▾   [I-A] I-B I-C          + New                         │
│ Query…                 Filters: none ▾      Sort: Security, then used ▾   │
├──┬───┬────────────────────────┬──────────────────┬────────┬─────┬────┬───┤
│  │ T │ Primary label          │ Context          │ Owner  │ Sec │Use │Rel│
├──┼───┼────────────────────────┼──────────────────┼────────┼─────┼────┼───┤
│  │ L │ AWS production         │ X / production   │ Shared │  !  │ 3d │ 8 │
│  │ K │ SSH prod               │ X / production   │ Shared │  !  │12d │ 9 │
│  │ L │ GitLab                 │ Platform         │ Work   │ ok  │now │ 5 │
│  │ T │ GitLab TOTP            │ Platform         │ Work   │ ok  │now │ 1 │
│  │ C │ Platform billing       │ Finance          │ Shared │  ▲  │12d │ 3 │
│  │ N │ Recovery notes         │ Personal         │ Me     │ ok  │30d │ 2 │
│  │ … │                        virtualized rows                       …  │
└──┴───┴────────────────────────┴──────────────────┴────────┴─────┴────┴───┘
```

### B. I-A with focused row

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ All credentials ▾   [I-A] I-B I-C          + New                         │
│ Query…                 Filters: none ▾      Sort: Security, then used ▾   │
├──┬───┬────────────────────────┬──────────────────┬────────┬─────┬────┬───┤
│  │ L │ AWS production         │ X / production   │ Shared │  !  │ 3d │ 8 │
│  │ K │ SSH prod               │ X / production   │ Shared │  !  │12d │ 9 │
│  │ L │ GitLab                 │ Platform         │ Work   │ ok  │now │ 5 │
│▸ │ T │ GitLab TOTP            │ Platform         │ Work   │ ok  │now │ 1 │
│  │ C │ Platform billing       │ Finance          │ Shared │  ▲  │12d │ 3 │
└──┴───┴────────────────────────┴──────────────────┴────────┴─────┴────┴───┘
```

`▸` is focus only. It is not selection.

### C. I-A with multi-selection

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ 3 selected  Review  Tag  Move  Export metadata  Send to Relations  Clear │
├──┬───┬────────────────────────┬──────────────────┬────────┬─────┬────┬───┤
│✓ │ L │ AWS production         │ X / production   │ Shared │  !  │ 3d │ 8 │
│✓ │ K │ SSH prod               │ X / production   │ Shared │  !  │12d │ 9 │
│▸ │✓ │ T │ AWS API token       │ X / staging      │ Shared │  ▲  │61d │ 4 │
│  │ L │ GitLab                 │ Platform         │ Work   │ ok  │now │ 5 │
└──┴───┴────────────────────────┴──────────────────┴────────┴─────┴────┴───┘
```

The third row is both focused and selected; the first two are selected but not
focused.

### D. I-A with Q-A open

```text
┌────────────────────────────────────────────────────────────────────────────┐
│  │ L │ AWS production         │ X / production   │ Shared │  !  │ 3d │ 8 │
│▸ │ K │ SSH prod               │ X / production   │ Shared │  !  │12d │ 9 │
│  └───────────────────────────────────────────────────────────────────────┐ │
│    SSH prod · SSH key · deploy@prod · Shared                            │ │
│    Security: rotation overdue 12 days · Hosts: 3 · Relations: 9        │ │
│    [Copy public key] [Open object] [Explore relations]                  │ │
│  ──────────────────────────────────────────────────────────────────────┘ │
│  │ T │ AWS API token          │ X / staging      │ Shared │  ▲  │61d │ 4 │
│  │ L │ GitLab                 │ Platform         │ Work   │ ok  │now │ 5 │
└────────────────────────────────────────────────────────────────────────────┘
```

### E. I-A with active filtering/query

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ All credentials ▾   [I-A] I-B I-C          + New                         │
│ Query: aws              Security: action needed ▾   Sort: Risk ▾          │
├──┬───┬────────────────────────┬──────────────────┬────────┬─────┬────┬───┤
│  │ L │ AWS production         │ X / production   │ Shared │  !  │ 3d │ 8 │
│  │ K │ AWS deploy key         │ X / production   │ Shared │  !  │12d │ 9 │
│  │ T │ AWS API token          │ X / staging      │ Shared │  ▲  │61d │ 4 │
└──┴───┴────────────────────────┴──────────────────┴────────┴─────┴────┴───┘
```

## 13. Canonical interaction walkthrough

### Step 1 — Unlock

```text
Visible state:
  I-A Dense Ledger / All credentials

State owner:
  InventorySession revision IS1

NavigationHistory:
  current = Inventory(IS1)
  no new entry created by unlock
```

### Step 2 — Focus AWS production

```text
Visible state:
  AWS production receives keyboard focus

State owner:
  Ephemeral I-A interaction state

Revision change:
  none

NavigationHistory:
  unchanged
```

### Step 3 — Space

```text
Visible state:
  Q-A Inline Peek expands below AWS production

State owner:
  transient.quickPeek(target = AWS production)

Revision change:
  none

NavigationHistory:
  unchanged
```

### Step 4 — Esc

```text
Visible state:
  Q-A dismissed; exact I-A row geometry returns

State owner:
  transient = none

Revision change:
  none

NavigationHistory:
  unchanged
```

### Step 5 — Enter

```text
Visible state:
  Object Workspace / O-B opens AWS production

State owner:
  WorkspaceDocument AWS production

Revision change:
  InventorySession IS1 remains immutable and restorable

NavigationHistory:
  GLOBAL NAV
  push NavigationEntry:
    mode = Inventory
    stateOwnerId = InventorySession
    revisionId = IS1
```

## 14. Decided / Proposed / Open

### DECIDED

- I-A is the default Inventory presentation after unlock.
- The common projection is stable across object types.
- Ledger is the dominant I-A spatial surface.
- Q-A is inline, transient, and history-free.
- Focus and selection are distinct.
- Enter is Global Navigation to O-B.
- I-A/I-B/I-C presentation changes are local InventorySession revisions.
- Relation count enters R-B through Global Navigation.
- Large inventories use the same navigation model.

### PROPOSED

- One compact global chrome strip.
- Two compact Inventory-local chrome rows at most.
- Sticky column header and a single ledger scroll owner.
- I-A row height of approximately 32–40 px.
- Inline Q-A height of approximately 48–80 px.
- I-A starts with security-priority sorting, then recent usage.
- At narrow desktop widths, Type, Primary label, and Security stay pinned.
- Selection actions use a conditional strip rather than permanent viewport
  occupation.

### OPEN

- Whether default sort should be security-first, last-used-first, or restored
  per user/session preference.
- Whether relation count is a direct count, a typed-count summary, or both.
- Whether users need per-saved-view column configurations.
- Whether Q-A may expose controlled copy actions for all secret-bearing types
  under a uniform reveal/copy security policy.

## 15. Spatial invariants

- Ledger remains the dominant spatial surface in I-A.
- Global chrome does not consume operational workspace unnecessarily.
- Selection and focus are distinct.
- Quick Peek never destroys Inventory context.
- Quick Peek creates no history revision.
- Entering Object Workspace is a global navigation transition.
- I-A/I-B/I-C changes are local InventorySession revisions.
- Large inventories do not require fundamentally different navigation.
- Important object state can be scanned without opening the object.
- Bulk operations emerge from selection rather than permanently occupying the
  viewport.
- No local presentation transition pollutes Global NavigationHistory.
- I-A contains no persistent inspector.
- Relation exploration is entered explicitly; no relation graph expands inside
  the ledger.
