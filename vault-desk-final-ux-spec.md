# Vault Desk — Final Desktop UX Specification

## Status

This document concludes UX architecture for the desktop product.

- **REQUIRED** means implementation must preserve the behavior and ownership.
- **IMPLEMENTATION CHOICE** means the document selects the simplest consistent
  implementation detail.

No new modes, navigation semantics, or history behavior are introduced here.

## 1. Canonical product map

```text
Inventory
  I-A Dense Ledger                 primary
  I-B Faceted Outline              alternate local presentation
  I-C Query Composer               advanced local presentation
  Q-A Inline Peek                  transient

Object Workspace
  O-B Object-specific pages        primary document presentation
  O-E Workflow Dossier             document-local workflow depth

Relationship Exploration
  R-B Typed Adjacency              primary presentation
  R-A Cascading Relation Sets      local traversal presentation
  R-C Set Notebook                 local set-analysis presentation

Global Search
  transient cross-mode resolver
```

The accepted I-A Dense Ledger specification is authoritative for Inventory:
[`vault-desk-i-a-dense-ledger-spatial-spec.md`](vault-desk-i-a-dense-ledger-spatial-spec.md).

## 2. Final global chrome

### 2.1 Global chrome anatomy

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ Vault identity ▾   Back  Forward        Global Search ⌘K    Sync   Lock   │
├────────────────────────────────────────────────────────────────────────────┤
│ Conditional workspace tab strip                                           │
└────────────────────────────────────────────────────────────────────────────┘
```

| Element | Decision | Ownership |
| --- | --- | --- |
| Vault identity | **REQUIRED.** Active vault/account and account/settings menu. | Global application state |
| Back / Forward | **REQUIRED.** Browser-like cross-mode navigation only. | Global NavigationHistory |
| Global Search | **REQUIRED.** Transient resolver to Inventory, Object, or Relations. | Transient state |
| Sync | **REQUIRED.** Compact sync action/status. | Global vault state |
| Lock | **REQUIRED.** Compact lock action/status. | Global vault state |
| Workspace tabs | **REQUIRED.** Shown only when one or more documents are open. | Workspace |
| Mode-local chrome | **REQUIRED.** Starts below global chrome and optional tab strip. | Active mode/session |

### 2.2 Chrome geometry

At the canonical 1440 × 900 viewport:

```text
Global chrome:             44–52 px high, fixed
Workspace tab strip:       32–36 px high, fixed, conditional
Mode-local chrome:         mode-owned; below global chrome
Mode surface:              remaining viewport, mode-owned
```

**REQUIRED:** global chrome contains no permanent navigation sidebar, object
preview, filter panel, or dashboard metrics.

**IMPLEMENTATION CHOICE:** when no workspace document is open, reserve no
empty tab-strip space.

## 3. O-B Object Workspace

### 3.1 Purpose

O-B is the full document surface for one credential object. It is entered only
through Global Navigation or workspace tab activation. It never retains an
Inventory list or a persistent inspector.

### 3.2 Viewport anatomy

```text
Global chrome                         fixed
Conditional workspace tabs            fixed
Object identity header                 sticky in document scroll root
Immediate-use strip                    sticky while relevant fields exist
Type-specific document body            document scroll owner
Object-local footer actions/history    in document flow
```

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ Global chrome                                                              │
├────────────────────────────────────────────────────────────────────────────┤
│ [AWS production ×] [SSH prod ×] [Recovery notes ×]                        │
├────────────────────────────────────────────────────────────────────────────┤
│ Type · Primary label · Context · Ownership · Security · Relations          │
│ Immediate-use fields / actions                                             │
├────────────────────────────────────────────────────────────────────────────┤
│ Type-specific document body                                                │
│                                                                            │
│                                                                            │
└────────────────────────────────────────────────────────────────────────────┘
```

### 3.3 Object identity header

**REQUIRED:** every O-B document begins with a stable identity header:

```text
Type
Primary label
Context summary
Ownership/sharing
Highest-priority security state
Relation count / Explore relations action
Document actions: Edit, More
```

The header is sticky within the object document scroll root. It does not
contain full field values, an Inventory summary, or an embedded relationship
workspace.

### 3.4 Immediate-use strip

**REQUIRED:** the highest-frequency/use fields are immediately reachable in
the O-B page itself. O-D is not a separate state.

| Object type | Immediate-use fields/actions |
| --- | --- |
| Login/password | Username, password availability, TOTP availability, copy/reveal actions |
| SSH key | Fingerprint, public key availability, copy public key |
| Secure note | Protected content availability, reveal/read action |
| Credit card | Masked number, expiry, reveal/copy action |

**IMPLEMENTATION CHOICE:** immediate-use strip remains sticky only while it
fits with the identity header; otherwise the header stays sticky and the strip
returns to normal document flow.

### 3.5 Login/password composition

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ Login · AWS production · Project X / production · Shared · ! reused        │
│ deploy@prod                                              [Edit] [More ▾]   │
├────────────────────────────────────────────────────────────────────────────┤
│ USE                                                                         │
│ Username         deploy@prod                                   [Copy]      │
│ Password         available                                     [Reveal][Copy]│
│ TOTP             824 551 · 18s                                [Copy]      │
│ Passkey          enabled                                       [Manage]    │
├────────────────────────────────────────────────────────────────────────────┤
│ ACCESS CONTEXT                                                              │
│ Sites/services · identities · scopes · ownership                           │
├────────────────────────────────────────────────────────────────────────────┤
│ SECURITY                                                                    │
│ Reused with 2 credentials                         [Explore relations]     │
├────────────────────────────────────────────────────────────────────────────┤
│ RELATED                                                                     │
│ SSH prod · AWS API token · Recovery set                   [Peek] [Open]    │
└────────────────────────────────────────────────────────────────────────────┘
```

### 3.6 SSH key composition

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ SSH key · SSH prod · Project X / production · Shared · ! stale             │
│ deploy@prod                                              [Edit] [More ▾]   │
├────────────────────────────────────────────────────────────────────────────┤
│ USE                                                                         │
│ Fingerprint      SHA256:…                                      [Copy]      │
│ Public key       ssh-ed25519 AAA…                              [Copy]      │
├────────────────────────────────────────────────────────────────────────────┤
│ BINDINGS                                                                    │
│ Hosts            prod-01 · prod-02 · bastion                 [Explore]    │
│ Identity         deploy@prod                                  [Open]       │
│ Context          Project X / production                                   │
├────────────────────────────────────────────────────────────────────────────┤
│ SECURITY                                                                    │
│ Rotation overdue by 12 days                              [Start rotation]  │
├────────────────────────────────────────────────────────────────────────────┤
│ HISTORY / RELATED                                                          │
│ Change history · host credentials · recovery material                      │
└────────────────────────────────────────────────────────────────────────────┘
```

### 3.7 Secure note composition

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ Secure note · Production recovery notes · Shared · Platform team            │
│                                                        [Edit] [More ▾]      │
├────────────────────────────────────────────────────────────────────────────┤
│ CONTENT                                                                     │
│ [Reveal protected content]                                                 │
│                                                                            │
│ Full protected note content occupies the primary document area after reveal│
├────────────────────────────────────────────────────────────────────────────┤
│ REVIEW                                                                      │
│ Last reviewed · owner · stale-procedure state                               │
├────────────────────────────────────────────────────────────────────────────┤
│ RELATED                                                                     │
│ AWS production · SSH prod · Recovery set                   [Peek] [Open]   │
└────────────────────────────────────────────────────────────────────────────┘
```

### 3.8 Credit card composition

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ Card · Platform billing · Finance · Shared · ▲ expires                     │
│                                                        [Edit] [More ▾]      │
├────────────────────────────────────────────────────────────────────────────┤
│ USE                                                                         │
│ Number           •••• 4242                                    [Reveal][Copy]│
│ Expiry           09 / 29                                    [Review]       │
│ Holder           Platform team                                             │
├────────────────────────────────────────────────────────────────────────────┤
│ BILLING CONTEXT                                                             │
│ AWS · Cloudflare · Stripe                                  [Explore]      │
├────────────────────────────────────────────────────────────────────────────┤
│ SECURITY / RENEWAL                                                          │
│ Expiring in 4 months                                  [Start renewal]     │
└────────────────────────────────────────────────────────────────────────────┘
```

### 3.9 Edit state

**REQUIRED:** Edit is an in-document state of the active WorkspaceDocument.
It does not create a new Global NavigationEntry.

```text
Normal document → Edit command → field-level editable document → Save/Cancel
```

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ Editing AWS production                                 [Cancel] [Save]    │
├────────────────────────────────────────────────────────────────────────────┤
│ Username          [ deploy@prod                                         ]  │
│ Password          [ Generate / set secret                               ]  │
│ Context           [ Project X ] [ production ]                            │
│ Ownership         [ Platform team                                      ▾ ] │
│ Relations         [ SSH prod ] [ API token ] [+ Add relation]            │
└────────────────────────────────────────────────────────────────────────────┘
```

Unsaved draft is WorkspaceDocument-local state and blocks implicit document
destruction according to the frozen document lifecycle rules.

### 3.10 Security/remediation entry

**REQUIRED:** a security issue is visible in the identity header and relevant
type-specific section. Selecting a short remediation action behaves as follows:

| Action | Result |
| --- | --- |
| Explore affected objects | Global Navigation to R-B rooted at current object/issue |
| Review linked issue | Global Navigation to R-B or explicit relation set |
| Rotate/change one local credential | O-B edit state if short/local |
| Multi-step rotation/review | O-B → O-E WorkspaceDocument-local workflow depth |

### 3.11 Related-object interaction

Related objects are compact references in object document flow.

```text
Related object reference
  [Peek]   transient type/context/security summary
  [Open]   activate/create workspace document through Global Navigation
  [Explore] Global Navigation to R-B rooted on relation/object
```

No related-object inspector remains pinned beside the document.

### 3.12 O-B → O-E workflow depth

**REQUIRED:** transition to O-E is a WorkspaceDocument-local revision.
It does not create a Global NavigationEntry.

```text
O-B normal object page
  → Start rotation / Start renewal / Review incident / Complex edit
  → O-E Workflow Dossier
```

O-E retains object identity, document tab, draft state, and return context.
Local Back restores the preceding O-B document revision.

### 3.13 Desktop behavior

| Width | Behavior |
| --- | --- |
| Narrow desktop: 980–1180 px | Header stays one compact identity line; immediate-use fields stack; long metadata moves below primary actions; no Inventory panel appears. |
| Normal desktop: 1440 px | Identity header, immediate-use strip, and type-specific body fit in one document surface. |
| Wide desktop: 1800+ px | Type-specific sections may use additional internal columns where semantically useful, such as SSH material/bindings. No generic second inspector column. |

### 3.14 Object exceptional states

| State | Required behavior |
| --- | --- |
| Loading | Preserve document identity header; body shows type-neutral loading structure. |
| Error | Keep object identity and return/close controls; show retry and error scope. |
| Missing/deleted object | Document becomes unavailable state; Back/Close resolves via frozen document lifecycle. |
| Empty optional section | Omit section body; do not show placeholder panel. |
| No immediate secret | Immediate-use strip shows available primary action appropriate to type. |

## 4. R-B Relationship Exploration

### 4.1 Purpose

R-B is the primary relation-centric mode. It answers directional questions:

```text
What points to this object?
What does this object point to?
Which typed relations form the current set?
```

R-B is not a node-link graph by default and does not contain a persistent
Object Workspace inspector.

### 4.2 Viewport anatomy

```text
Global chrome                         fixed
Conditional workspace tabs            fixed
Relation-local chrome                 sticky in mode
Root/focus identity                   sticky in relation body
Incoming/outgoing relation groups     relation scroll owner
Conditional selection tray            sticky/conditional
```

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ Global chrome                                                              │
├────────────────────────────────────────────────────────────────────────────┤
│ Optional workspace tab strip                                               │
├────────────────────────────────────────────────────────────────────────────┤
│ Root: AWS production    Relation filter ▾   R-B R-A R-C   Send set →      │
├───────────────────────────────┬────────────────────────────────────────────┤
│ INCOMING                      │ OUTGOING                                   │
│ typed relation groups         │ typed relation groups                       │
│ relation rows                 │ relation rows                               │
├───────────────────────────────┴────────────────────────────────────────────┤
│ Conditional selection tray / set operations                                │
└────────────────────────────────────────────────────────────────────────────┘
```

### 4.3 Root/focus identity

**REQUIRED:** R-B has one explicit root/focus identity at a time. It shows:

```text
Root type
Primary label
Context/ownership summary
Highest security state
Incoming count / outgoing count
Current typed-edge filter
```

The root can be an object, identity, service, project, environment, team,
security incident, or derived relation set.

### 4.4 Incoming and outgoing groups

Each side is ordered by relation type, then stable object label.

```text
INCOMING
  belongs-to
    Acme organisation
  used-by
    Platform team
    deploy@prod

OUTGOING
  contains
    SSH prod
    AWS API token
  uses
    deploy@prod
  protects
    Recovery set
```

Each relation row exposes:

```text
selection mark
related node type
primary label
typed edge label
context/ownership summary
highest security state
relation count
```

### 4.5 Filtering and pivot

| Action | Result | Ownership |
| --- | --- | --- |
| Relation type filter | Show only selected edge types | RelationSession local revision |
| Direction filter | Incoming, outgoing, or both | RelationSession local revision |
| Context/security filter | Restrict related object rows | RelationSession local revision |
| Pivot on related node | Make node root of current relation session | RelationSession local revision |
| Open object | Enter O-B for node | Global Navigation |
| Send set to Inventory | Enter derived Inventory set | Global Navigation |

### 4.6 Selection and set handling

R-B selection is a RelationSession-local selected-node set. Selection tray
appears only when one or more relation rows are selected.

```text
3 selected  [Open objects] [Create set] [Send to Inventory] [Clear]
```

Selecting objects does not mutate the root, filters, or Global Navigation.

### 4.7 R-B → R-A / R-C

| Target | Entry condition | Ownership |
| --- | --- | --- |
| R-A Cascading Relation Sets | User chooses traversal/path action for current root or selected node | RelationSession local revision |
| R-C Set Notebook | User explicitly creates/analyzes named sets, intersections, exclusions, or blast radius | RelationSession local revision |

Global Back from R-A/R-C returns to the prior cross-mode context while
restoring the exact current RelationSession revision.

### 4.8 Project X example

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ Root: Project X                  Direction: Both     Relation: All ▾       │
├───────────────────────────────┬────────────────────────────────────────────┤
│ INCOMING                      │ OUTGOING                                   │
│ belongs-to                    │ contains                                   │
│   Acme                        │   AWS production · Login · !               │
│ used-by                       │   SSH prod · SSH key · !                   │
│   Platform team               │ uses                                       │
│                               │   deploy@prod · Identity · ok               │
└───────────────────────────────┴────────────────────────────────────────────┘
```

### 4.9 Reused-secret blast-radius example

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ Root: Password fingerprint #F32      Relation: shares-secret-with          │
├───────────────────────────────┬────────────────────────────────────────────┤
│ INCOMING                      │ OUTGOING                                   │
│ used-by                       │ affects                                    │
│ ✓ AWS production · !          │   Project X                                │
│ ✓ GitHub CI bot · !           │   production                               │
│ ✓ AWS staging · !             │   staging                                  │
├───────────────────────────────┴────────────────────────────────────────────┤
│ 3 selected  [Create set] [Send to Inventory] [Open object]                 │
└────────────────────────────────────────────────────────────────────────────┘
```

### 4.10 Related-object scale

| Related objects | Required behavior |
| --- | --- |
| ~5 | Both direction groups show all rows; root and relation labels dominate. |
| ~50 | Groups are collapsible by edge type; each group shows count and virtualized rows. |
| ~500 | Relation type, direction, context, and security filters are required; virtualized rows; group counts remain visible; no default graph. |

### 4.11 Desktop behavior

| Width | Behavior |
| --- | --- |
| Narrow desktop: 980–1180 px | Incoming/outgoing groups remain stacked vertically in one mode scroll root; root/filter chrome stays sticky. |
| Normal desktop: 1440 px | Incoming and outgoing groups occupy equal side-by-side regions. |
| Wide desktop: 1800+ px | Increase related-row metadata width; preserve two directional regions; never add a permanent object detail pane. |

### 4.12 Relation exceptional states

| State | Required behavior |
| --- | --- |
| Root has no relations | Show root identity and explicit zero incoming/outgoing groups; allow return or pivot to context. |
| Relation load failure | Preserve root/filter state and provide retry. |
| Related node deleted | Preserve relation row as unavailable/tombstone until session refresh; do not silently alter set meaning. |
| Filter returns none | Preserve root and active filter summary; offer clear filter action. |
| Large relation set | Virtualize within groups; selection works against result-set identities, not only mounted rows. |

## 5. Canonical application frames — 1440 × 900

### 5.1 I-A Inventory

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ Vault ▾   ←  →                           Search ⌘K       Sync  Lock      │
├────────────────────────────────────────────────────────────────────────────┤
│ All credentials ▾   [I-A] I-B I-C                              + New     │
│ Query…                    Filters: none ▾      Sort: Security / used ▾    │
├──┬───┬────────────────────────┬──────────────────┬────────┬─────┬────┬───┤
│  │ T │ Primary label          │ Context          │ Owner  │ Sec │Use │Rel│
├──┼───┼────────────────────────┼──────────────────┼────────┼─────┼────┼───┤
│  │ L │ AWS production         │ X / production   │ Shared │  !  │ 3d │ 8 │
│  │ K │ SSH prod               │ X / production   │ Shared │  !  │12d │ 9 │
│  │ L │ GitLab                 │ Platform         │ Work   │ ok  │now │ 5 │
│  │ T │ GitLab TOTP            │ Platform         │ Work   │ ok  │now │ 1 │
│  │ … │                 virtualized ledger rows                         …│
└──┴───┴────────────────────────┴──────────────────┴────────┴─────┴────┴───┘
```

### 5.2 O-B Login object

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ Vault ▾   ←  →                           Search ⌘K       Sync  Lock      │
├────────────────────────────────────────────────────────────────────────────┤
│ [AWS production ×] [SSH prod ×]                                         │
├────────────────────────────────────────────────────────────────────────────┤
│ Login · AWS production · X / production · Shared · ! reused      Edit    │
│ deploy@prod                                                               │
├────────────────────────────────────────────────────────────────────────────┤
│ Username  deploy@prod [Copy]   Password available [Reveal] [Copy]         │
│ TOTP 824 551 / 18s [Copy]      Passkey enabled [Manage]                   │
├────────────────────────────────────────────────────────────────────────────┤
│ Access context · Security: reused with 2 · Related objects                 │
│ [Explore relations] [Open SSH prod] [Open recovery set]                    │
└────────────────────────────────────────────────────────────────────────────┘
```

### 5.3 O-B SSH object

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ Vault ▾   ←  →                           Search ⌘K       Sync  Lock      │
├────────────────────────────────────────────────────────────────────────────┤
│ [AWS production ×] [SSH prod ×]                                         │
├────────────────────────────────────────────────────────────────────────────┤
│ SSH key · SSH prod · X / production · Shared · ! stale              Edit │
│ deploy@prod                                                               │
├────────────────────────────────────────────────────────────────────────────┤
│ Fingerprint SHA256:… [Copy]      Public key ssh-ed25519… [Copy]           │
├────────────────────────────────────────────────────────────────────────────┤
│ Bindings: prod-01 · prod-02 · bastion · deploy@prod [Explore]             │
│ Rotation overdue 12 days [Start rotation]                                 │
└────────────────────────────────────────────────────────────────────────────┘
```

### 5.4 R-B Relations

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ Vault ▾   ←  →                           Search ⌘K       Sync  Lock      │
├────────────────────────────────────────────────────────────────────────────┤
│ Root: AWS production   Direction: Both ▾  Relation: All ▾  R-B R-A R-C    │
├───────────────────────────────┬────────────────────────────────────────────┤
│ INCOMING                      │ OUTGOING                                   │
│ used-by                       │ uses                                       │
│ Platform team · Team          │ deploy@prod · Identity                      │
│                               │ SSH prod · SSH key · !                     │
│                               │ protects · Recovery set                     │
├───────────────────────────────┴────────────────────────────────────────────┤
│ 2 selected   Create set   Send to Inventory   Open object                  │
└────────────────────────────────────────────────────────────────────────────┘
```

### 5.5 O-E Remediation

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ Vault ▾   ←  →                           Search ⌘K       Sync  Lock      │
├────────────────────────────────────────────────────────────────────────────┤
│ [AWS production ×] [SSH prod ×]                                         │
├────────────────────────────────────────────────────────────────────────────┤
│ AWS production · Rotation workflow · ! reused                            │
├────────────────────────────────────────────────────────────────────────────┤
│ 1 Current credential     verified                                         │
│ 2 Affected relations     GitHub CI bot · AWS staging                      │
│ 3 Replace secret         Generate / set replacement                       │
│ 4 Verify linked objects  pending                                           │
│ 5 Retire previous secret pending                                           │
├────────────────────────────────────────────────────────────────────────────┤
│ [Save draft] [Cancel workflow] [Complete rotation]                        │
└────────────────────────────────────────────────────────────────────────────┘
```

### 5.6 I-C Query Composer

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ Vault ▾   ←  →                           Search ⌘K       Sync  Lock      │
├────────────────────────────────────────────────────────────────────────────┤
│ Inventory Query Composer                                                 │
│ Scope: Project X   Include: Shared + Needs attention + Login/Key/Token   │
│ Query: aws                                                               │
├────────────────────────────────────────────────────────────────────────────┤
│ RESULT SET — 3 objects                                                    │
│ ✓ AWS production · X / prod · Shared · ! · 3d · 8                         │
│ ✓ AWS deploy key · X / prod · Shared · ! · 12d · 9                        │
│   AWS API token  · X / staging · Shared · ▲ · 61d · 4                    │
├────────────────────────────────────────────────────────────────────────────┤
│ [Save query] [Review selected] [Send to Relations]                        │
└────────────────────────────────────────────────────────────────────────────┘
```

## 6. Final implementation contract

### 6.1 Global components

| Component | Contract |
| --- | --- |
| `GlobalChrome` | **REQUIRED:** vault identity, Back, Forward, Global Search, Sync, Lock. |
| `WorkspaceTabStrip` | **REQUIRED:** conditional document tabs; passive switching follows frozen tab semantics. |
| `GlobalSearchSurface` | **REQUIRED:** transient resolver only; clears before resolved navigation. |

### 6.2 Inventory components

| Component | Contract |
| --- | --- |
| `InventoryMode` | **REQUIRED:** owns active InventorySession activation. |
| `InventoryLocalChrome` | **REQUIRED:** set identity, presentation switch, query/filter/sort, contextual create. |
| `DenseLedger` | **REQUIRED:** I-A common projection, virtualized rows, sticky header, one scroll root. |
| `LedgerSelectionStrip` | **REQUIRED:** conditional selection actions only. |
| `InlinePeek` | **REQUIRED:** Q-A transient inline expansion; no revision or navigation entry. |

### 6.3 Object components

| Component | Contract |
| --- | --- |
| `ObjectWorkspace` | **REQUIRED:** activates one WorkspaceDocument without Inventory residue. |
| `ObjectIdentityHeader` | **REQUIRED:** stable type/label/context/ownership/security/relation identity. |
| `ImmediateUseStrip` | **REQUIRED:** type-aware high-frequency copy/reveal/use actions. |
| `ObjectTypeBody` | **REQUIRED:** type-specific composition; no one-form-for-all-types abstraction. |
| `ObjectEditState` | **REQUIRED:** WorkspaceDocument-local edit/draft state. |
| `WorkflowDossier` | **REQUIRED:** O-E document-local remediation depth. |

### 6.4 Relations components

| Component | Contract |
| --- | --- |
| `RelationshipMode` | **REQUIRED:** activates RelationSession revision. |
| `RelationRootHeader` | **REQUIRED:** root identity, direction/type filters, local R-B/R-A/R-C switch. |
| `TypedAdjacencyGroups` | **REQUIRED:** R-B incoming/outgoing typed relation rows. |
| `RelationSelectionTray` | **REQUIRED:** conditional selected-node actions. |
| `TraversalView` | **REQUIRED:** R-A local RelationSession presentation. |
| `SetNotebook` | **REQUIRED:** R-C advanced local RelationSession presentation. |

### 6.5 Transient components

| Component | Contract |
| --- | --- |
| `GlobalSearchSurface` | **REQUIRED:** no durable state after resolution. |
| `InlinePeek` | **REQUIRED:** one target; transient; inline; history-free. |
| `RelatedObjectPeek` | **IMPLEMENTATION CHOICE:** reuse transient peek primitive with object-document origin. |

### 6.6 Shared interaction primitives

| Primitive | Contract |
| --- | --- |
| Focus | **REQUIRED:** singular keyboard target; distinct from selection. |
| Selection set | **REQUIRED:** explicit multi-object/node IDs and range anchor. |
| Relation entry | **REQUIRED:** explicit Global Navigation from Inventory/Object to R-B. |
| Object entry | **REQUIRED:** Enter opens object; Cmd/Ctrl+Enter opens/promotes pinned tab. |
| Local presentation change | **REQUIRED:** immutable owner revision, no Global NavigationEntry. |
| Checkpoint | **REQUIRED:** Global departure captures exact current owner revision plus live interaction checkpoint. |

### 6.7 State ownership

| State | Owner |
| --- | --- |
| Global Back/Forward entries | `GlobalNavigationHistory` |
| I-A/I-B/I-C revision | `InventorySession` |
| Inventory focus/selection/scroll at runtime | Live Inventory interaction state |
| Inventory departure focus/selection/scroll | Immutable Inventory navigation checkpoint |
| O-B/O-E/document edits | `WorkspaceDocument` |
| R-B/R-A/R-C revision | `RelationSession` |
| Quick Peek | Transient state |
| Global Search | Transient state |
| Column layout preferences | User layout preferences |

### 6.8 Keyboard shortcuts

| Shortcut | Required result |
| --- | --- |
| `⌘K` / `Ctrl+K` | Open Global Search transient resolver |
| `Alt+←` / `Alt+→` | Global Back / Forward only |
| `↑` / `↓` in I-A | Move focus; preserve selection |
| `Shift+↑` / `Shift+↓` in I-A | Extend selected range |
| `Space` in I-A | Open/retarget Q-A Inline Peek |
| `Esc` in I-A with Q-A | Dismiss Q-A only |
| `Enter` in I-A/R-B | Global Navigation to O-B for focused object |
| `⌘Enter` / `Ctrl+Enter` | Open/promote pinned workspace document |
| `⌘W` / `Ctrl+W` | Close active workspace document under frozen close rules |
| `⌘1…9` / `Ctrl+1…9` | Passive workspace tab activation; no global history entry |
| `←` / `→` in R-B | Traverse local relation focus/pivot controls as implemented by R-B |

### 6.9 Required responsive rules

- **REQUIRED:** no desktop breakpoint introduces a permanent generic sidebar.
- **REQUIRED:** no breakpoint turns O-B into Inventory plus inspector.
- **REQUIRED:** I-A preserves Type, Primary label, and Security when columns
  compress.
- **REQUIRED:** R-B stacks directional groups below viable side-by-side width.
- **REQUIRED:** workspace tabs remain conditional and horizontally scrollable
  before they wrap into additional chrome rows.
- **IMPLEMENTATION CHOICE:** minimum desktop width is approximately 980 px;
  below this, preserve mode semantics with local horizontal data overflow rather
  than inventing a mobile architecture.

## 7. Final UX invariants

- **REQUIRED:** Inventory remains the default post-unlock context.
- **REQUIRED:** I-A remains the dominant Inventory spatial surface.
- **REQUIRED:** Object Workspace is a document, not a persistent inspector.
- **REQUIRED:** Relationship Exploration is directional/typed, not a default
  node-link graph.
- **REQUIRED:** Global Search and I-C are separate concepts.
- **REQUIRED:** Q-A is transient and creates neither local nor global history.
- **REQUIRED:** O-B → O-E is WorkspaceDocument-local.
- **REQUIRED:** I-A/I-B/I-C and R-B/R-A/R-C changes are local owner revisions.
- **REQUIRED:** Global Back/Forward traverses cross-mode contexts only.
- **REQUIRED:** no local presentation transition pollutes Global NavigationHistory.
- **REQUIRED:** no persistent generic sidebar or persistent inspector is added.
