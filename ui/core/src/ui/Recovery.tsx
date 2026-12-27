// The recovery phrase while the vault is open: a screen of its own, asked for
// after unlocking until there is a checked phrase, and opened from its row on
// the Account page. The words are held in a ref, never in React state, and
// dropped when the screen goes; typed ones stay in their fields.
import { useCallback, useEffect, useRef, useState, type ReactNode } from "react";
import type { Backend, Revealed } from "../backend";
import { currentLang, t, type Key } from "../i18n";
import { Level } from "../model/types";
import { RecoveryState, type RecoveryStatus } from "../settings/types";
import { faultWords } from "./fault";
import { Actions, Form, GateStrip, Note, Row, Secret, Submit } from "./Gate";
import { Icon } from "./Icons";
import { Kbd, Mark, useCore } from "./marks";
import { WORD_COUNT, WordInput, WordList, type WordInputHandle } from "./recovery-words";
import type { SecretInputHandle } from "./secret-input";
import { useSettingsMaybe } from "./settings-context";

/// What the screen opens on.
export enum RecoveryStart {
  Intro = "intro",
  Create = "create",
  Check = "check",
}
enum Step {
  Intro = "intro",
  Password = "password",
  Words = "words",
  Check = "check",
  Done = "done",
}
const FIRST: Record<RecoveryStart, Step> = { [RecoveryStart.Intro]: Step.Intro, [RecoveryStart.Create]: Step.Password, [RecoveryStart.Check]: Step.Check };

const NEEDS_CODE = "err.recoveryNeedsCode";
const PENDING_EXISTS = "err.recoveryPendingExists";
const isFault = (e: unknown, code: string) => (e instanceof Error ? e.message : String(e)).trim().startsWith(code);

export type RecoveryScreenProps = {
  backend: Backend;
  start: RecoveryStart;
  status: RecoveryStatus;
  email: string;
  server: string;
  onClose: () => void;
};

export function RecoveryScreen({ backend, start, status: initial, email, server, onClose }: RecoveryScreenProps) {
  const [status, setStatus] = useState(initial);
  const [step, setStep] = useState(FIRST[start]);
  // The unchecked phrase the person agreed to give up, and whether a checked
  // one stood before: as they were shown, not as they are by now.
  const replacing = useRef(initial.pendingId);
  const hadChecked = useRef(initial.confirmedAt !== null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [needsCode, setNeedsCode] = useState(false);
  const [filled, setFilled] = useState({ password: false, code: false });
  const [count, setCount] = useState(0);
  const password = useRef<SecretInputHandle>(null);
  const code = useRef<SecretInputHandle>(null);
  const typed = useRef<WordInputHandle>(null);
  const paper = useRef<{ words: Revealed; mark: string; email: string } | null>(null);
  const alive = useRef(false);
  useEffect(() => {
    alive.current = true;
    return () => {
      alive.current = false;
      paper.current?.words.drop();
      paper.current = null;
    };
  }, []);

  const go = (next: Step) => {
    setError(null);
    setCount(0);
    setNeedsCode(false);
    setFilled({ password: false, code: false });
    setStep(next);
  };
  // Another device may check or make a phrase while this one only asks.
  const waiting = step === Step.Intro;
  useEffect(() => {
    if (!waiting) return;
    let live = true;
    const off = backend.subscribe(() => {
      backend.recoveryStatus?.().then(
        (s) => {
          if (!live) return;
          if (!s || s.state === RecoveryState.Active) onClose();
          else setStatus(s);
        },
        () => undefined,
      );
    });
    return () => {
      live = false;
      off();
    };
  }, [backend, waiting, onClose]);

  const back = step === Step.Password || step === Step.Check ? () => (step === Step.Check && paper.current ? go(Step.Words) : start === RecoveryStart.Intro ? go(Step.Intro) : onClose()) : null;
  const backRef = useRef(back);
  backRef.current = busy ? null : back;
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== "Escape" || !backRef.current) return;
      e.preventDefault();
      backRef.current();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  const run = async (work: () => Promise<void>) => {
    if (busy) return;
    setBusy(true);
    setError(null);
    try {
      await work();
    } catch (e) {
      setError(faultWords(e));
    } finally {
      setBusy(false);
    }
  };
  const create = () =>
    run(async () => {
      if (!backend.recoveryCreate || !backend.recoveryStatus) throw new Error("this app cannot make a recovery phrase");
      try {
        const made = await backend.recoveryCreate({ password: password.current!.read(), code: needsCode ? code.current!.read().trim() : null, replacePending: replacing.current });
        // Locked while the words were on their way.
        if (!alive.current) return made.words.drop();
        paper.current = made;
        go(Step.Words);
      } catch (e) {
        if (isFault(e, NEEDS_CODE) && !needsCode) return setNeedsCode(true);
        if (!isFault(e, PENDING_EXISTS)) throw e;
        // The other device's phrase is shown before it may be replaced.
        const now = await backend.recoveryStatus();
        if (!now) throw e;
        setStatus(now);
        if (now.state === RecoveryState.Active) {
          replacing.current = null;
          hadChecked.current = true;
          throw e;
        }
        go(Step.Intro);
        setError(faultWords(e));
      }
    });
  const check = () =>
    run(async () => {
      if (!backend.recoveryConfirm) throw new Error("this app cannot check a recovery phrase");
      await backend.recoveryConfirm(typed.current!.read());
      paper.current?.words.drop();
      paper.current = null;
      go(Step.Done);
    });
  const checkPending = () => {
    hadChecked.current = status.confirmedAt !== null;
    go(Step.Check);
  };
  const make = () => {
    replacing.current = status.pendingId;
    hadChecked.current = status.confirmedAt !== null;
    go(Step.Password);
  };

  const problem = error && (
    <Row>
      <div className="gate-err" role="alert">
        <Mark level={Level.Critical} words={error} />
      </div>
    </Row>
  );
  const leave = (words: Key) => (
    <button type="button" className="btn" onClick={onClose} disabled={busy}>
      {t(words)}
    </button>
  );
  const goBack = (
    <button type="button" className="btn" onClick={() => back?.()} disabled={busy}>
      {t(step === Step.Check && paper.current ? "rec.again" : "gate.back")}
      <Kbd>Esc</Kbd>
    </button>
  );

  let body: ReactNode;
  if (step === Step.Intro) {
    const pending = status.state === RecoveryState.Pending;
    body = (
      <Form
        title={t(pending ? "rec.introPending" : "rec.introMissing")}
        sub={t(pending ? (status.confirmedAt ? "rec.introReplacedBody" : "rec.introPendingBody") : "rec.introMissingBody")}
        busy={busy}
        onSubmit={() => (pending ? checkPending() : make())}
        className="rec-plain"
      >
        {problem}
        <Actions>
          <Submit label={pending ? "rec.onPaper" : "rec.create"} busyLabel="rec.create" busy={false} disabled={busy} />
          {pending && (
            <button type="button" className="btn" onClick={make}>
              {t("rec.notOnPaper")}
            </button>
          )}
          {leave("rec.later")}
        </Actions>
      </Form>
    );
  } else if (step === Step.Password) {
    body = (
      <Form title={t("rec.introMissing")} sub={t(replacing.current ? "rec.replacePendingBody" : hadChecked.current ? "rec.replaceActiveBody" : "rec.passwordBody")} busy={busy} onSubmit={() => void create()} className="rec-form">
        <Secret label={t("gate.password")} handle={password} onFilled={(f) => setFilled((x) => ({ ...x, password: f }))} disabled={busy} autoFocus />
        {needsCode && (
          <>
            <Note>{t("rec.needsCode")}</Note>
            <Secret label={t("rec.code")} handle={code} onFilled={(f) => setFilled((x) => ({ ...x, code: f }))} disabled={busy} autoFocus numeric />
          </>
        )}
        {problem}
        <Actions>
          <Submit label="rec.show" busyLabel="rec.making" busy={busy} disabled={busy || !filled.password || (needsCode && !filled.code)} />
          {goBack}
        </Actions>
      </Form>
    );
  } else if (step === Step.Words) {
    const p = paper.current!;
    body = (
      <Form title={t("rec.words")} sub={t("rec.wordsBody")} busy={false} onSubmit={() => go(Step.Check)}>
        <div className="rec-wide">
          <WordList words={p.words.value.split(" ")} />
        </div>
        <Row label={t("rec.email")} group>
          <span className="rec-mark">{p.email}</span>
        </Row>
        <Row label={t("rec.mark")} group>
          <span className="rec-mark">{p.mark}</span>
        </Row>
        <Note faint>{t("rec.markBody")}</Note>
        <Actions>
          <button type="submit" className="btn solid gate-go">
            {t("rec.written")}
          </button>
          {leave("rec.stop")}
        </Actions>
      </Form>
    );
  } else if (step === Step.Check) {
    body = (
      <Form title={t("rec.checkTitle")} sub={t("rec.checkBody")} busy={busy} onSubmit={() => count === WORD_COUNT && void check()} className="rec-plain">
        <div className="rec-wide">
          <WordInput ref={typed} onCount={setCount} disabled={busy} autoFocus />
        </div>
        {problem}
        <Actions>
          <Submit label="rec.checkGo" busyLabel="rec.checking" busy={busy} disabled={busy || count < WORD_COUNT} />
          {goBack}
        </Actions>
      </Form>
    );
  } else {
    body = (
      <Form title={t("rec.doneTitle")} sub={t("rec.doneBody")} busy={false} onSubmit={onClose} className="rec-plain">
        {hadChecked.current && <Note>{t("rec.doneReplaced")}</Note>}
        <Actions>
          <Submit label="rec.close" busyLabel="rec.close" busy={false} disabled={false} />
        </Actions>
      </Form>
    );
  }
  return (
    <div className="gate">
      <GateStrip crumb={{ icon: "key", key: "rec.title" }} email={email} server={server} onBack={busy ? null : back} />
      <main className="gate-stage">
        <div className="gate-sheet">
          <div className="gate-doc" key={step}>
            {body}
          </div>
        </div>
      </main>
    </div>
  );
}

const day = (iso: string) => new Date(iso).toLocaleDateString(currentLang(), { day: "numeric", month: "long", year: "numeric" });

/// The phrase's row in the Sign-in section; none where the server knows no
/// phrases.
export function RecoveryRow() {
  const b = useCore().backend;
  const open = useSettingsMaybe()?.openRecovery;
  const [status, setStatus] = useState<RecoveryStatus | null>(null);
  const [failed, setFailed] = useState<string | null>(null);
  const read = useCallback(() => {
    b.recoveryStatus?.().then(
      (s) => {
        setStatus(s);
        setFailed(null);
      },
      (e: unknown) => setFailed(faultWords(e)),
    );
  }, [b]);
  useEffect(() => {
    read();
    return b.subscribe(read);
  }, [b, read]);
  if (failed) return <Mark level={Level.Critical} words={t("rec.failed", { reason: failed })} />;
  if (!status || !open) return null;
  const { state, confirmedAt, pendingSince } = status;
  const hint =
    state === RecoveryState.Missing ? t("rec.missingHint") : state === RecoveryState.Pending ? t("rec.pendingHint", { date: pendingSince ? day(pendingSince) : "—" }) : t("rec.activeHint", { date: confirmedAt ? day(confirmedAt) : "—" });
  const make: Key = state === RecoveryState.Missing ? "rec.create" : state === RecoveryState.Pending ? "rec.another" : "rec.replace";
  return (
    <div className="set">
      <span className="set-t">
        <b>{t("rec.title")}</b>
        <span className="set-h">{hint}</span>
      </span>
      <span className="set-acts">
        {state === RecoveryState.Pending && (
          <button type="button" className="btn solid" onClick={() => open(RecoveryStart.Check, status)}>
            {t("rec.check")}
          </button>
        )}
        <button type="button" className={state === RecoveryState.Missing ? "btn solid" : "btn quiet"} onClick={() => open(RecoveryStart.Create, status)}>
          <Icon name="key" />
          {t(make)}
        </button>
      </span>
    </div>
  );
}
