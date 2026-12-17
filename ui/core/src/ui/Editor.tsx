// An item's document as a form: the same hero and sections, each value an
// input in its place. `EditDocument` is an opened item turned into its form
// (the line does not move); `NewDocument` is a new item's, in the place the
// line stands in. A stored secret shows dots and "Replace": it is never
// fetched to fill an input. A generated password is shown for a moment, like
// a revealed one, and its value is let go when the form is done.
import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent,
  type ReactNode,
} from "react";
import { t, text, type Key, type Text } from "../i18n";
import { type Lead, LeadTile, Hue } from "../doc/spec";
import {
  KIND_FIELDS,
  KINDS,
  formForNew,
  formFromDetail,
  kindOfVerb,
  placeOptions,
  placeValue,
  placementOf,
  problems,
  switchKind,
  typedSlots,
  customId,
  type CustomField,
  type FieldSpec,
  type Form,
  type SecretSlot,
} from "../edit/draft";
import { FieldRefill } from "../edit/refill";
import { type ItemDetail, type SecretRef, ItemKind, SecretField } from "../model/types";
import { useAct } from "./act";
import { type GeneratorOptions, GeneratorKind } from "../writes";
import { Place } from "./Document";
import { Icon } from "./Icons";
import { BtnIcon, DropdownSelect, IconButton, Kbd, Mark, Tile, hueOf, nodeLead, useCore } from "./marks";
import { REVEAL_MS, dotsFor, useReportUnlessLocked } from "./secret";
import { useWrites, type GenPrefs, type WritesApi } from "./writes-context";
import "./edit.css";
import { SecretInput, type SecretInputHandle } from "./secret-input";
import { Phase } from "./feedback";
import { SshKeyBlock } from "./SshKeyEdit";

const say = (x: Text) => text(x);
const KIND_ICON: Record<ItemKind, string> = {
  [ItemKind.Login]: "login",
  [ItemKind.Card]: "card",
  [ItemKind.SecureNote]: "note",
  [ItemKind.Identity]: "identity",
  [ItemKind.SshKey]: "key",
};
const SECTION: Record<ItemKind, Key> = {
  [ItemKind.Login]: "doc.signIn",
  [ItemKind.Card]: "kind.card",
  [ItemKind.SecureNote]: "doc.contents",
  [ItemKind.Identity]: "kind.identity",
  [ItemKind.SshKey]: "doc.key",
};
/// The dots a stored secret shows, by the key the page uses for it.
/// The form's secret slots that name a stored secret of the item, to copy.
const COPY_FIELD: Record<string, Exclude<SecretField, SecretField.Custom>> = {
  password: SecretField.Password,
  totp: SecretField.Totp,
  number: SecretField.CardNumber,
  code: SecretField.CardCode,
};
const DOTS_KEY: Record<string, string> = {
  number: "cardNumber",
  code: "cardCode",
  password: "password",
};

/// Where a form's secret fields hand it their handles.
type Slots = { register: (id: string, h: SecretInputHandle | null) => void };
const SlotsContext = createContext<Slots | null>(null);
function useSlots(): Slots {
  const s = useContext(SlotsContext);
  if (!s) throw new Error("a secret field was drawn outside a form");
  return s;
}

function useApi(): WritesApi {
  const w = useWrites();
  if (!w) throw new Error("a form was drawn where the app gives no writes");
  return w;
}

// ---------- the documents ----------

/// An opened item, edited in its own document.
export function EditDocument({
  nodeId,
  detail,
}: {
  nodeId: string;
  detail: ItemDetail;
}) {
  const { dir } = useCore();
  const w = useApi();
  const key = `edit:${detail.item.id}`;
  const form = w.form(key);
  useLayoutEffect(() => {
    if (!w.form(key)) w.setForm(key, formFromDetail(detail));
  }, [w, key, detail]);
  if (!form) return null;
  const n = dir.node(nodeId);
  return (
    <FormSheet
      formKey={key}
      form={form}
      lead={nodeLead(dir, nodeId, true)}
      what={
        <>
          <Place ids={n.home.slice(0, -1)} what={{ key: "edit.editing" }} />
          {n.why && (
            <div className="state">
              <Mark level={n.level} words={n.why} />
            </div>
          )}
        </>
      }
      owner={{ orgId: detail.item.orgId }}
      itemId={detail.item.id}
      fresh={false}
    />
  );
}

/// A new item, made in the place the line stands in.
export function NewDocument({
  at,
  verb,
  arg,
}: {
  at: string | null;
  verb: string;
  arg: string;
}) {
  const { dir, store } = useCore();
  const w = useApi();
  const kind = kindOfVerb(verb);
  if (!kind) throw new Error(`"${verb}" makes no item`);
  const key = `new:${at ?? "root"}`;
  const form = w.form(key);
  useLayoutEffect(() => {
    const f = w.form(key);
    if (!f) w.setForm(key, formForNew(kind, placementOf(dir, at), arg.trim()));
    // The line names the kind: a kind typed into it is the form's.
    else if (f.kind !== kind) w.setForm(key, switchKind(f, kind));
  }, [w, key, kind, dir, at, arg]);
  if (!form) return null;
  const choose = (k: ItemKind) => {
    w.setForm(key, switchKind(form, k));
    const s = store.get().state;
    store.commitState(
      { ...s, verb: KINDS.find((x) => x.kind === k)!.verb, arg: "" },
      { replace: true },
    );
  };
  const opt = placeOptions(dir).find((o) => o.value === placeValue(form.place));
  const lead: Lead =
    (form.kind === ItemKind.Login || form.kind === ItemKind.Identity) && form.name.trim()
      ? { tile: LeadTile.Letter, of: form.name, hue: hueOf(form.name) }
      : {
          tile: LeadTile.Icon,
          icon: KIND_ICON[form.kind],
          hue:
            form.kind === ItemKind.SshKey
              ? Hue.Cyan
              : form.kind === ItemKind.SecureNote
                ? Hue.Mint
                : Hue.Sky,
        };
  return (
    <FormSheet
      formKey={key}
      form={form}
      lead={lead}
      what={
        <div className="place">
          <span>{t(`edit.new.${form.kind}` as Key)}</span>
          <span className="sl">·</span>
          <span>{opt ? say(opt.label) : t("personal")}</span>
        </div>
      }
      kinds={choose}
      fresh
    />
  );
}

// ---------- the sheet ----------

enum Tab {
  Main = "main",
  Fields = "fields",
  Notes = "notes",
  Where = "where",
}

function FormSheet({
  formKey,
  form,
  lead,
  what,
  owner,
  kinds,
  fresh,
  itemId,
}: {
  formKey: string;
  form: Form;
  lead: Lead;
  what: ReactNode;
  owner?: { orgId: string | null };
  kinds?: (k: ItemKind) => void;
  fresh: boolean;
  /// The item being changed; absent for a new one.
  itemId?: string;
}) {
  const { dir } = useCore();
  const w = useApi();
  const root = useRef<HTMLDivElement>(null);
  const title = useRef<HTMLInputElement>(null);
  const [gen, setGen] = useState<string | null>(null);
  // The sheet is read in tabs; every tab stays drawn (a secret typed in one is read at the save).
  const [tab, setTab] = useState<Tab>(Tab.Main);
  // Which custom field is being edited/added: index in form.custom, or -1 for new.
  const [editingField, setEditingField] = useState<number | null>(null);
  const [fieldDraft, setFieldDraft] = useState<CustomField | null>(null);
  const customSec = useRef<HTMLElement>(null);
  const tabs: { id: Tab; label: Key }[] = [
    { id: Tab.Main, label: SECTION[form.kind] },
    { id: Tab.Fields, label: "edit.customFields" },
    ...(form.kind === ItemKind.SecureNote ? [] : [{ id: Tab.Notes, label: "edit.notes" as Key }]),

  ];
  const openFieldEditor = (index: number | null, hidden: boolean) => {
    const existing = index !== null ? form.custom[index] : null;
    setFieldDraft(existing ?? { id: customId(), name: "", was: null, hidden, value: "", secret: { stored: false, input: hidden ? { set: "" } : null } });
    setEditingField(index ?? -1);
    setTab(Tab.Fields);
  };
  const saveFieldDraft = () => {
    if (!fieldDraft) return;
    if (editingField === -1) {
      set({ custom: [...form.custom, fieldDraft] });
    } else if (editingField !== null) {
      set({ custom: form.custom.map((c, i) => i === editingField ? fieldDraft : c) });
    }
    setEditingField(null);
    setFieldDraft(null);
  };
  const cancelFieldDraft = () => { setEditingField(null); setFieldDraft(null); };
  const busy = w.saving === formKey;
  const wrong = problems(form);
  const set = useCallback(
    (f: Partial<Form>) => w.setForm(formKey, { ...form, ...f }),
    [w, formKey, form],
  );
  // The secret fields, by slot: their values are read only here, at the
  // moment of saving, and the fields are emptied as they are read.
  const handles = useRef(new Map<string, SecretInputHandle>());
  const slots = useMemo<Slots>(
    () => ({
      register: (id, h) => {
        if (h) handles.current.set(id, h);
        else handles.current.delete(id);
      },
    }),
    [],
  );
  // What a refused save took, kept while this form lives and put back into
  // the fields each time they are drawn (edit/refill.ts).
  const refill = useRef(new FieldRefill());
  const save = useCallback(() => {
    if (problems(form).length || w.saving) return;
    refill.current.drop();
    const typed = new Map<string, string>();
    for (const id of typedSlots(form)) {
      const h = handles.current.get(id);
      if (!h) throw new Error(`the secret field "${id}" is not drawn`);
      typed.set(id, h.take());
    }
    void w.save(formKey, typed);
  }, [w, formKey, form]);
  // What a refused save took from the fields goes back into them: when the
  // form is drawn again (a refused edit), and when a refusal comes back to a
  // form that stayed drawn (a refused new item).
  const turn = w.refillTurn(formKey);
  useLayoutEffect(() => {
    refill.current.apply(w.refill(formKey), (id) => handles.current.get(id));
    // `turn` is what moves it; `w` is a new object on every change.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [formKey, turn]);
  const cancel = useCallback(() => w.cancel(formKey), [w, formKey]);

  useEffect(() => {
    title.current?.focus();
  }, []);
  // ⌘S and Esc reach the form wherever the focus is not in the line.
  useEffect(() => {
    const onKey = (e: globalThis.KeyboardEvent) => {
      if (e.target !== document.body) return;
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "s") {
        e.preventDefault();
        save();
      } else if (e.key === "Escape") {
        if (gen) setGen(null);
        else cancel();
      }
    };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, [save, cancel, gen]);
  // The form as the focused field found it: what Esc in that field puts back,
  // so earlier edits elsewhere and in it survive. A secret is never put back.
  const initial = useRef(form);
  const reset = (id: string) => {
    const o = initial.current;
    if (id === "name") set({ name: o.name });
    else if (id.startsWith("v:")) {
      const k = id.slice(2);
      set({ values: { ...form.values, [k]: o.values[k] ?? "" } });
    } else if (id.startsWith("uri:")) {
      const i = Number(id.slice(4));
      set({ uris: form.uris.map((x, j) => (j === i ? (o.uris[j] ?? "") : x)) });
    } else if (id.startsWith("c:")) {
      const [, cid, what] = id.split(":") as [string, string, "name" | "value"];
      const was = o.custom.find((c) => c.id === cid);
      if (was) set({ custom: form.custom.map((c) => (c.id === cid ? { ...c, [what]: was[what] } : c)) });
    }
  };
  // Inside the form the keys are the form's: the columns do not walk, the
  // line does not open. ⌘K and the history keys still reach the window.
  const onKeyDown = (e: KeyboardEvent) => {
    const meta = e.metaKey || e.ctrlKey;
    if (meta && e.key.toLowerCase() === "s") {
      e.preventDefault();
      e.stopPropagation();
      save();
      return;
    }
    if (e.key === "Escape") {
      e.preventDefault();
      e.stopPropagation();
      // Field wizard: Esc closes the wizard.
      if (fieldDraft !== null) { cancelFieldDraft(); return; }
      // In a field, Esc leaves the field; the form is left by Esc outside one.
      const at = e.target as HTMLElement;
      if (gen) setGen(null);
      else if (at.matches("input, textarea, select")) {
        const id = at.getAttribute("data-reset");
        if (id) reset(id);
        at.blur();
      } else cancel();
      return;
    }
    if (!meta) e.stopPropagation();
  };

  const places = placeOptions(dir, owner);
  const fields = KIND_FIELDS[form.kind];
  return (
    <SlotsContext.Provider value={slots}>
      <div className="form" ref={root} onKeyDown={onKeyDown} onFocus={() => (initial.current = form)}>
        <fieldset disabled={busy}>
          <header className="edit-header">
            <Tile lead={lead} xl />
            <div className="hero-t">
              <input
                ref={title}
                className="in in-title"
                value={form.name}
                placeholder={t("edit.namePlaceholder")}
                aria-label={t("edit.name")}
                data-reset="name"
                spellCheck={false}
                autoComplete="off"
                onChange={(e) => set({ name: e.target.value })}
              />
              {what}
              {kinds && (
                <div
                  className="kinds"
                  role="radiogroup"
                  aria-label={t("edit.kind")}
                >
                  {KINDS.map((k) => (
                    <IconButton
                      key={k.kind}
                      icon={k.icon}
                      tip={t(k.label)}
                      className={form.kind === k.kind ? "on" : undefined}
                      onClick={() => kinds(k.kind)}
                    />
                  ))}
                </div>
              )}
              <div className="acts">
                <button
                  type="button"
                  className="btn solid"
                  disabled={busy || wrong.length > 0}
                  aria-busy={busy || undefined}
                  onClick={save}
                >
                  <BtnIcon icon="check" phase={busy ? Phase.Busy : Phase.Idle} />
                  {t(
                    busy ? "edit.saving" : fresh ? "edit.create" : "edit.save",
                  )}
                  <Kbd>⌘S</Kbd>
                </button>
                <button
                  type="button"
                  className="btn-cancel"
                  onClick={cancel}
                >
                  {t("ui.cancel")}
                </button>
                {wrong[0] && <span className="why">{t(wrong[0])}</span>}
              </div>
            </div>
          </header>
          <div className="edit-body">
          <div className="tabs" role="tablist">
            {tabs.map((x) => (
              <button key={x.id} type="button" role="tab" aria-selected={tab === x.id} className={`tab${tab === x.id ? " on" : ""}`} onClick={() => setTab(x.id)}>
                {t(x.label)}
              </button>
            ))}
          </div>

          <section hidden={tab !== Tab.Main} className="sec">
            <div className="sec-h">
              <h2 className="h2">{t(SECTION[form.kind])}</h2>
            </div>
            {fields.map((f) => (
              <FieldRow
                key={f.key}
                spec={f}
                form={form}
                set={set}
                gen={gen}
                setGen={setGen}
                {...(itemId ? { itemId } : {})}
              />
            ))}
            {form.ssh && (
              <SshKeyBlock
                ssh={form.ssh}
                fresh={fresh}
                {...(itemId ? { itemId } : {})}
                onKey={(d) => set({ ssh: { publicKey: d.publicKey, fingerprint: d.fingerprint, draft: d.id } })}
              />
            )}
            {form.ssh && (() => {
              // The tags the ssh plugin routes by: where the key opens, as whom, on which port.
              const tagRow = (tag: "kw-host" | "kw-user" | "kw-port", label: Key, hint: string) => (
                <Row key={tag} label={t(label)}>
                  <input
                    className="in mono"
                    value={form.tags[tag] ?? ""}
                    placeholder={hint}
                    spellCheck={false}
                    autoComplete="off"
                    aria-label={t(label)}
                    {...(tag === "kw-port" ? { inputMode: "numeric" as const } : {})}
                    onChange={(e) => {
                      const { [tag]: _, ...rest } = form.tags;
                      set({ tags: e.target.value ? { ...rest, [tag]: e.target.value } : rest });
                    }}
                  />
                </Row>
              );
              return (
                <>
                  {tagRow("kw-host", "field.hosts", "git.example.com, *.corp")}
                  <details className="fold" open={!!(form.tags["kw-user"] || form.tags["kw-port"])}>
                    <summary>{t("edit.ssh.more")}</summary>
                    {tagRow("kw-user", "field.sshUser", "git")}
                    {tagRow("kw-port", "field.sshPort", "22")}
                  </details>
                </>
              );
            })()}
            {form.kind === ItemKind.SecureNote && (
              <SecretRow
                slotId="notes"
                label={t("field.notes")}
                slot={form.notes}
                onSlot={(notes) => set({ notes })}
                multiline
                dots={dotsFor("notes")}
                {...(itemId ? { copy: { itemId, field: SecretField.Notes } } : {})}
              />
            )}

            {form.kind === ItemKind.Login &&
              form.uris.map((u, i) => (
                <Row key={`u${i}`} label={t("field.site")}>
                  <input
                    className="in mono"
                    value={u}
                    placeholder="https://"
                    spellCheck={false}
                    autoComplete="off"
                    aria-label={t("field.site")}
                    data-reset={`uri:${i}`}
                    onChange={(e) =>
                      set({
                        uris: form.uris.map((x, j) =>
                          j === i ? e.target.value : x,
                        ),
                      })
                    }
                  />
                  {form.uris.length > 1 && (
                    <span className="fa">
                      <IconButton
                        icon="close"
                        tip={t("edit.removeSite")}
                        className="tip-l"
                        onClick={() =>
                          set({ uris: form.uris.filter((_, j) => j !== i) })
                        }
                      />
                    </span>
                  )}
                </Row>
              ))}
            {form.kind === ItemKind.Login && (
              <Row label="">
                <span>
                  <button
                    type="button"
                    className="btn add"
                    onClick={() => set({ uris: [...form.uris, ""] })}
                  >
                    <Icon name="plus" />
                    {t("edit.addSite")}
                  </button>
                </span>
              </Row>
            )}
          </section>
          {(
            <section hidden={tab !== Tab.Fields} className="sec" ref={customSec}>
              {fieldDraft !== null ? (
                // ── mini wizard: add / edit a field ──────────────────────
                <div className="field-wiz">
                  <input
                    className="in"
                    value={fieldDraft.name}
                    placeholder={t("edit.fieldName")}
                    spellCheck={false}
                    autoComplete="off"
                    autoFocus
                    aria-label={t("edit.fieldName")}
                    onChange={(e) => setFieldDraft({ ...fieldDraft, name: e.target.value })}
                  />
                  {fieldDraft.hidden ? (
                    <SecretRow
                      slotId={`draft:${fieldDraft.id}`}
                      label={t("edit.fieldValue")}
                      slot={fieldDraft.secret}
                      onSlot={(secret) => setFieldDraft({ ...fieldDraft, secret })}
                      dots={dotsFor("password")}
                    />
                  ) : (
                    <input
                      className="in"
                      value={fieldDraft.value}
                      placeholder={t("edit.fieldValue")}
                      spellCheck={false}
                      autoComplete="off"
                      aria-label={t("edit.fieldValue")}
                      onChange={(e) => setFieldDraft({ ...fieldDraft, value: e.target.value })}
                    />
                  )}
                  <div className="field-wiz-foot">
                    <button type="button" className="btn solid" onClick={saveFieldDraft}>
                      <Icon name="check" />
                      {t(editingField === -1 ? "edit.addField" : "edit.save")}
                    </button>
                    <button type="button" className="btn-cancel" onClick={cancelFieldDraft}>
                      {t("ui.cancel")}
                    </button>
                  </div>
                </div>
              ) : (
                // ── field list (read-only rows + add buttons) ─────────────
                <>
                  {form.custom.map((c, i) => {
                    const move = (by: -1 | 1) => {
                      const next = [...form.custom];
                      [next[i], next[i + by]] = [next[i + by]!, next[i]!];
                      set({ custom: next });
                    };
                    return (
                      <div key={c.id} className="custom-row">
                        <span className="custom-row-name">{c.name || <span className="faint">{t("edit.fieldName")}</span>}</span>
                        <span className="custom-row-val">
                          {c.hidden ? <span className="dots">{dotsFor("password")}</span> : <span>{c.value}</span>}
                        </span>
                        <span className="custom-row-acts">
                          <IconButton icon="edit" tip={t("edit.editField")} onClick={() => openFieldEditor(i, c.hidden)} />
                          <IconButton className="reorder" icon="up" tip={t("edit.moveUp")} onClick={() => move(-1)} disabled={i === 0} />
                          <IconButton className="reorder" icon="down" tip={t("edit.moveDown")} onClick={() => move(1)} disabled={i === form.custom.length - 1} />
                          <IconButton icon="close" tip={t("edit.removeField")} onClick={() => set({ custom: form.custom.filter((_, j) => j !== i) })} />
                        </span>
                      </div>
                    );
                  })}
                  <div className="field-add-row">
                    {[false, true].map((hidden) => (
                      <button key={String(hidden)} type="button" className="btn add" onClick={() => openFieldEditor(null, hidden)}>
                        <Icon name={hidden ? "lock" : "plus"} />
                        {t(hidden ? "edit.addHiddenField" : "edit.addField")}
                      </button>
                    ))}
                  </div>
                </>
              )}
            </section>
          )}

          {form.kind !== ItemKind.SecureNote && (
            <section hidden={tab !== Tab.Notes} className="sec notes-sec">
              <div className="sec-h">
                <h2 className="h2">{t("edit.notes")}</h2>
              </div>
              {form.notes.stored || form.notes.input ? (
                <SecretRow
                  slotId="notes"
                  label={t("field.notes")}
                  slot={form.notes}
                  onSlot={(notes) => set({ notes })}
                  multiline
                  dots={dotsFor("notes")}
                  {...(itemId ? { copy: { itemId, field: SecretField.Notes } } : {})}
                />
              ) : (
                <SecretRow
                  slotId="notes"
                  label={t("field.notes")}
                  slot={{ stored: false, input: { set: "" } }}
                  onSlot={(notes) => set({ notes })}
                  multiline
                  dots={dotsFor("notes")}
                  {...(itemId ? { copy: { itemId, field: SecretField.Notes } } : {})}
                />
              )}
            </section>
          )}

          </div>{/* edit-body */}
          {/* ── persistent footer: place + favorite + reprompt, always visible ── */}
          <footer className="edit-footer">
            <div className="edit-footer-place">
              <span className="edit-footer-label">{t("edit.place")}</span>
              <DropdownSelect
                value={placeValue(form.place)}
                options={[
                  ...(!places.some((o) => o.value === placeValue(form.place)) ? [{ value: placeValue(form.place), label: t("edit.placeHere") }] : []),
                  ...places.map((o) => ({ value: o.value, label: text(o.label) })),
                ]}
                onChange={(v) => {
                  const o = places.find((x) => x.value === v);
                  if (!o) return;
                  set({ place: o.place });
                }}
              />
            </div>
            <label className="edit-footer-toggle">
              <Switch on={form.favorite} label={t("edit.favorite")} onChange={(favorite) => set({ favorite })} />
              <span>{t("edit.favorite")}</span>
            </label>
            <label className="edit-footer-toggle">
              <Switch on={form.reprompt} label={t("edit.reprompt")} onChange={(reprompt) => set({ reprompt })} />
              <span>{t("edit.reprompt")}</span>
            </label>
          </footer>
        </fieldset>
      </div>
    </SlotsContext.Provider>
  );
}

// ---------- rows ----------


/// A row's name: the words, or, for a field the person named, an input.
function RowName({ label, onLabel, reset }: { label: string; onLabel?: (v: string) => void; reset?: string }) {
  if (!onLabel) return <span className="k">{label}</span>;
  return (
    <input
      className="in name"
      value={label}
      spellCheck={false}
      autoComplete="off"
      aria-label={t("edit.fieldName")}
      placeholder={t("edit.fieldName")}
      title={label}
      {...(reset ? { "data-reset": reset } : {})}
      onChange={(e) => onLabel(e.target.value)}
    />
  );
}

function Row({
  label,
  children,
  top,
  onLabel,
  actions,
  reset,
}: {
  label: string;
  children: ReactNode;
  top?: boolean;
  onLabel?: (v: string) => void;
  actions?: ReactNode;
  /// What Esc in the name input puts back (see `Editor`'s reset).
  reset?: string;
}) {
  return (
    <div className={`f fe${top ? " top" : ""}${onLabel ? " has-name" : ""}`}>
      <RowName label={label} {...(onLabel ? { onLabel } : {})} {...(reset ? { reset } : {})} />
      {children}
      {actions && <span className="fa">{actions}</span>}
    </div>
  );
}

function FieldRow({
  spec,
  form,
  set,
  gen,
  setGen,
  itemId,
}: {
  spec: FieldSpec;
  form: Form;
  set: (f: Partial<Form>) => void;
  gen: string | null;
  setGen: (k: string | null) => void;
  itemId?: string;
}) {
  const label = t(spec.label);
  const value = (k: string) => form.values[k] ?? "";
  const put = (k: string, v: string) =>
    set({ values: { ...form.values, [k]: v } });
  if (spec.parts) {
    const [a, b] = spec.parts;
    return (
      <Row label={label}>
        <span className="parts">
          <input
            className="in mono short"
            value={value(a)}
            placeholder={t("edit.mm")}
            inputMode="numeric"
            maxLength={2}
            aria-label={t("edit.expMonth")}
            data-reset={`v:${a}`}
            onChange={(e) => put(a, e.target.value.replace(/\D/g, ""))}
          />
          <span className="sl">/</span>
          <input
            className="in mono year"
            value={value(b)}
            placeholder={t("edit.yyyy")}
            inputMode="numeric"
            maxLength={4}
            aria-label={t("edit.expYear")}
            data-reset={`v:${b}`}
            onChange={(e) => put(b, e.target.value.replace(/\D/g, ""))}
          />
        </span>
      </Row>
    );
  }
  if (spec.secret)
    return (
      <SecretRow
        slotId={spec.key}
        label={label}
        slot={form.secrets[spec.key] ?? { stored: false, input: null }}
        onSlot={(s) => set({ secrets: { ...form.secrets, [spec.key]: s } })}
        multiline={!!spec.multiline}
        dots={dotsFor(DOTS_KEY[spec.key] ?? null)}
        {...(itemId && COPY_FIELD[spec.key] ? { copy: { itemId, field: COPY_FIELD[spec.key]! } } : {})}
        {...(spec.placeholder ? { placeholder: t(spec.placeholder) } : {})}
        {...(spec.generate
          ? {
              generator: {
                open: gen === spec.key,
                toggle: () => setGen(gen === spec.key ? null : spec.key),
                close: () => setGen(null),
              },
            }
          : {})}
      />
    );
  if (spec.readOnly)
    return (
      <Row label={label}>
        <span className={`v${spec.mono ? " mono" : ""}`}>
          {value(spec.key) || (
            <span className="faint">{t("edit.derived")}</span>
          )}
        </span>
      </Row>
    );
  return (
    <Row label={label}>
      <input
        className={`in${spec.mono ? " mono" : ""}`}
        value={value(spec.key)}
        spellCheck={false}
        autoComplete="off"
        aria-label={label}
        data-reset={`v:${spec.key}`}
        onChange={(e) => put(spec.key, e.target.value)}
      />
    </Row>
  );
}

/// A secret's row: an input whose value is masked unless it is shown. A
/// stored secret shows dots in it until the eye is pressed, which puts the
/// stored value there to be looked at and changed; what is not typed is not
/// changed. Cleared: a word that it goes, and the way back.
function SecretRow({
  slotId,
  label,
  slot,
  onSlot,
  multiline,
  dots = dotsFor(null),
  placeholder,
  generator,
  copy,
  onLabel,
  actions,
  reset,
}: {
  copy?: SecretRef;
  onLabel?: (v: string) => void;
  actions?: ReactNode;
  reset?: string;
  slotId: string;
  label: string;
  slot: SecretSlot;
  onSlot: (s: SecretSlot) => void;
  multiline?: boolean;
  dots?: string;
  placeholder?: string;
  generator?: { open: boolean; toggle: () => void; close: () => void };
}) {
  const w = useApi();
  const { report, backend, reprompt } = useCore();
  const fail = useReportUnlessLocked();
  const act = useAct();
  const [shown, setShown] = useState(false);
  const [looking, setLooking] = useState(false);
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const handle = useRef<SecretInputHandle | null>(null);
  const edited = useRef(false);
  // A value only looked at goes with the hiding; one that was typed stays,
  // masked again.
  const hide = useCallback(() => {
    if (timer.current) clearTimeout(timer.current);
    timer.current = null;
    setShown(false);
    if (!edited.current) handle.current?.clear();
  }, []);
  const show = useCallback(() => {
    if (timer.current) clearTimeout(timer.current);
    setShown(true);
    timer.current = setTimeout(hide, REVEAL_MS);
  }, [hide]);
  // A value shown goes back to dots when the window is left, as a revealed
  // one does.
  useEffect(() => {
    const onBlur = () => hide();
    window.addEventListener("blur", onBlur);
    return () => {
      window.removeEventListener("blur", onBlur);
      if (timer.current) clearTimeout(timer.current);
    };
  }, [hide]);

  const slots = useSlots();
  const [filled, setFilled] = useState(false);
  const i = slot.input;
  const marked = !!i && "set" in i;
  const cleared = !!i && "clear" in i;
  edited.current = marked;
  const canLook = !!copy && slot.stored && !marked;
  // The stored value, put into the field for a look; it never marks the slot
  // changed, only typing does.
  const look = async () => {
    if (!copy) return;
    setLooking(true);
    try {
      if (!(await reprompt.confirm(copy.itemId))) return;
      const r = await backend.reveal(copy);
      try {
        if (!handle.current) throw new Error("a stored value has no field to go to");
        handle.current.set(r.value, true);
      } finally {
        r.drop();
      }
      show();
    } catch (e) {
      fail(e);
    } finally {
      setLooking(false);
    }
  };
  const bind = useCallback(
    (h: SecretInputHandle | null) => {
      handle.current = h;
      slots.register(slotId, h);
    },
    [slots, slotId],
  );
  // The form learns only that a field is being typed into, never what.
  const onFilled = (f: boolean) => {
    setFilled(f);
    if (f && !marked) onSlot({ stored: slot.stored, input: { set: "" } });
  };

  // A generated value goes straight into the field and is let go at once:
  // it lives in the field's own value until the save takes it.
  const generate = async (opts: GeneratorOptions) => {
    const g = await w.writes.generate(opts);
    try {
      if (!handle.current)
        throw new Error("a generated value has no field to go to");
      handle.current.set(g.value);
    } finally {
      g.drop();
    }
    if (!marked) onSlot({ stored: slot.stored, input: { set: "" } });
    show();
  };
  // The dice turns while a value is made; the value fades into the field
  // (each new one again: the turn's parity names the animation anew).
  const [making, setMaking] = useState(false);
  const [madeTurn, setMadeTurn] = useState(0);
  const run = (opts: GeneratorOptions) => {
    if (making) return;
    setMaking(true);
    generate(opts)
      .then(() => setMadeTurn((n) => n + 1))
      .catch(report)
      .finally(() => setMaking(false));
  };
  const optsOf = (p: GenPrefs): GeneratorOptions =>
    p.kind === GeneratorKind.Password ? p.password : p.passphrase;

  let control: ReactNode;
  if (cleared)
    control = <span className="v faint">{t("edit.willClear")}</span>;
  else
    control = (
      <SecretInput
        ref={bind}
        className={`in mono${shown ? "" : " masked"}`}
        shown={shown}
        multiline={!!multiline}
        rows={4}
        onFilled={onFilled}
        aria-label={label}
        reset={`s:${slotId}`}
        placeholder={placeholder ?? (slot.stored && !marked ? dots : "")}
      />
    );
  return (
    <div
      className={`f fe${multiline && !cleared ? " top" : ""}${onLabel ? " has-name" : ""}`}
      {...(madeTurn ? { "data-made": madeTurn % 2 ? "odd" : "even" } : {})}
    >
      <RowName label={label} {...(onLabel ? { onLabel } : {})} {...(reset ? { reset } : {})} />
      {control}
      <span className="fa">
        {actions}
        {!cleared && (
          <IconButton
            icon="eye"
            tip={shown ? t("ui.hide") : t("ui.reveal")}
            onClick={shown ? hide : canLook && !filled ? () => void look() : show}
            phase={looking ? Phase.Busy : Phase.Idle}
            disabled={!filled && !canLook}
          />
        )}
        {generator && (
          <>
            <IconButton
              icon="dice"
              phase={making ? Phase.Busy : Phase.Idle}
              tip={t("edit.generate")}
              onClick={() => run(optsOf(w.gen))}
            />
            <span className="gen-at">
              <IconButton
                icon="tune"
                tip={t("edit.genOptions")}
                className={`tip-l${generator.open ? " on" : ""}`}
                onClick={generator.toggle}
              />
              {generator.open && (
                <GenPop
                  prefs={w.gen}
                  setPrefs={w.setGen}
                  onGenerate={(p) => run(optsOf(p))}
                  busy={making}
                  onClose={generator.close}
                />
              )}
            </span>
          </>
        )}
        {copy && slot.stored && !marked && !cleared && (
          <IconButton icon="copy" tip={t("ui.copy")} onClick={() => void act({ copy })} />
        )}
        {slot.stored && !marked && !cleared && (
          <IconButton
            icon="close"
            tip={t("edit.clear")}
            className="tip-l"
            onClick={() => {
              hide();
              onSlot({ stored: true, input: { clear: true } });
            }}
          />
        )}
        {slot.stored && (marked || cleared) && (
          <IconButton
            icon="undo"
            tip={t("edit.keepStored")}
            className="tip-l"
            onClick={() => {
              edited.current = false;
              hide();
              onSlot({ stored: true, input: null });
            }}
          />
        )}
      </span>
    </div>
  );
}

function Switch({
  on,
  label,
  onChange,
}: {
  on: boolean;
  label: string;
  onChange: (v: boolean) => void;
}) {
  return (
    <button
      type="button"
      role="switch"
      aria-checked={on}
      aria-label={label}
      className={`switch${on ? " on" : ""}`}
      onClick={() => onChange(!on)}
    />
  );
}

// ---------- the generator's options ----------

function GenPop({
  prefs,
  setPrefs,
  onGenerate,
  busy,
  onClose,
}: {
  prefs: GenPrefs;
  setPrefs: (p: GenPrefs) => void;
  onGenerate: (p: GenPrefs) => void;
  busy: boolean;
  onClose: () => void;
}) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const onDown = (e: PointerEvent) => {
      const at = ref.current?.parentElement;
      if (at && !at.contains(e.target as Node)) onClose();
    };
    document.addEventListener("pointerdown", onDown);
    return () => document.removeEventListener("pointerdown", onDown);
  }, [onClose]);
  const change = (p: GenPrefs) => {
    setPrefs(p);
    onGenerate(p);
  };
  const pw = prefs.password;
  const pp = prefs.passphrase;
  const sets = (["upper", "lower", "digits", "symbols"] as const).filter(
    (k) => pw[k],
  );
  const SETS: [
    keyof typeof pw & ("upper" | "lower" | "digits" | "symbols"),
    string,
    Key,
  ][] = [
    ["upper", "A–Z", "edit.gen.upper"],
    ["lower", "a–z", "edit.gen.lower"],
    ["digits", "0–9", "edit.gen.digits"],
    ["symbols", "!@#", "edit.gen.symbols"],
  ];
  return (
    <div
      className="gen"
      ref={ref}
      role="dialog"
      aria-label={t("edit.genOptions")}
    >
      <div className="seg2" role="radiogroup">
        {[GeneratorKind.Password, GeneratorKind.Passphrase].map((k) => (
          <button
            key={k}
            type="button"
            role="radio"
            aria-checked={prefs.kind === k}
            className={prefs.kind === k ? "on" : undefined}
            onClick={() => change({ ...prefs, kind: k })}
          >
            {t(k === GeneratorKind.Password ? "edit.gen.password" : "edit.gen.passphrase")}
          </button>
        ))}
      </div>
      {prefs.kind === GeneratorKind.Password ? (
        <>
          <div className="gen-row">
            <span className="k">{t("edit.gen.length")}</span>
            <input
              type="range"
              className="range"
              min={8}
              max={64}
              value={pw.length}
              aria-label={t("edit.gen.length")}
              onChange={(e) =>
                change({
                  ...prefs,
                  password: { ...pw, length: Number(e.target.value) },
                })
              }
            />
            <span className="gen-n">{pw.length}</span>
          </div>
          <div className="gen-row">
            <span className="k">{t("edit.gen.sets")}</span>
            <span className="chips">
              {SETS.map(([k, label, tip]) => (
                <button
                  key={k}
                  type="button"
                  className={`chip${pw[k] ? " on" : ""}`}
                  aria-pressed={pw[k]}
                  aria-label={t(tip)}
                  title={t(tip)}
                  // The last set left stays: a password is made of something.
                  disabled={pw[k] && sets.length === 1}
                  onClick={() =>
                    change({ ...prefs, password: { ...pw, [k]: !pw[k] } })
                  }
                >
                  {label}
                </button>
              ))}
            </span>
          </div>
          <div className="gen-row">
            <span className="k">{t("edit.gen.similar")}</span>
            <span className="gen-pair">
              <Switch
                on={pw.avoidAmbiguous}
                label={t("edit.gen.avoid")}
                onChange={(v) =>
                  change({ ...prefs, password: { ...pw, avoidAmbiguous: v } })
                }
              />
              <span className="faint">{t("edit.gen.avoidHint")}</span>
            </span>
          </div>
        </>
      ) : (
        <>
          <div className="gen-row">
            <span className="k">{t("edit.gen.words")}</span>
            <input
              type="range"
              className="range"
              min={3}
              max={10}
              value={pp.words}
              aria-label={t("edit.gen.words")}
              onChange={(e) =>
                change({
                  ...prefs,
                  passphrase: { ...pp, words: Number(e.target.value) },
                })
              }
            />
            <span className="gen-n">{pp.words}</span>
          </div>
          <div className="gen-row">
            <span className="k">{t("edit.gen.separator")}</span>
            <input
              className="in mono short"
              value={pp.separator}
              maxLength={1}
              aria-label={t("edit.gen.separator")}
              onChange={(e) =>
                change({
                  ...prefs,
                  passphrase: { ...pp, separator: e.target.value },
                })
              }
            />
            <span />
          </div>
          <div className="gen-row">
            <span className="k">{t("edit.gen.form")}</span>
            <span className="chips">
              <button
                type="button"
                className={`chip sans${pp.capitalize ? " on" : ""}`}
                aria-pressed={pp.capitalize}
                onClick={() =>
                  change({
                    ...prefs,
                    passphrase: { ...pp, capitalize: !pp.capitalize },
                  })
                }
              >
                {t("edit.gen.capitalize")}
              </button>
              <button
                type="button"
                className={`chip sans${pp.number ? " on" : ""}`}
                aria-pressed={pp.number}
                onClick={() =>
                  change({
                    ...prefs,
                    passphrase: { ...pp, number: !pp.number },
                  })
                }
              >
                {t("edit.gen.number")}
              </button>
            </span>
          </div>
        </>
      )}
      <div className="gen-foot">
        <button
          type="button"
          className="btn quiet"
          onClick={() => onGenerate(prefs)}
          disabled={busy}
          aria-busy={busy || undefined}
        >
          <BtnIcon icon="dice" phase={busy ? Phase.Busy : Phase.Idle} />
          {t("edit.gen.again")}
        </button>
      </div>
    </div>
  );
}
