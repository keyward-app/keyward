// The 24 words of a recovery phrase: shown to be copied by hand, and typed
// back. Typed words live in their fields only (SecretInput); what the form is
// told is how many are filled.
import { useImperativeHandle, useRef, useState, type ClipboardEvent, type KeyboardEvent, type Ref } from "react";
import "./recovery.css";
import { t } from "../i18n";
import { SecretInput, type SecretInputHandle } from "./secret-input";

export const WORD_COUNT = 24;
const PLACES = Array.from({ length: WORD_COUNT }, (_, i) => i);
export function WordList({ words }: { words: string[] }) {
  return (
    <ol className="rec-words">
      {words.map((w, i) => (
        <li key={i} className="rec-word">
          <span className="rec-n">{i + 1}</span>
          <span className="rec-w">{w}</span>
        </li>
      ))}
    </ol>
  );
}

export type WordInputHandle = {
  /// The words as they stand, a space between them; the fields keep them, so
  /// that one mistake does not cost the other 23.
  read(): string;
};

export function WordInput({ ref, onCount, disabled, autoFocus }: { ref: Ref<WordInputHandle>; onCount: (n: number) => void; disabled: boolean; autoFocus: boolean }) {
  const fields = useRef<(SecretInputHandle | null)[]>([]);
  const filled = useRef<boolean[]>(PLACES.map(() => false));
  const [count, setCount] = useState(0);
  const wordAt = (i: number) => fields.current[i]!.read().trim().toLowerCase();
  useImperativeHandle(ref, () => ({ read: () => PLACES.map(wordAt).join(" ") }), []);
  const onFilled = (i: number, f: boolean) => {
    filled.current[i] = f;
    const n = filled.current.filter(Boolean).length;
    setCount(n);
    onCount(n);
  };
  const focus = (i: number) => fields.current[Math.max(0, Math.min(i, WORD_COUNT - 1))]?.focus();
  const onKey = (i: number, e: KeyboardEvent<HTMLElement>) => {
    if (e.key === " ") {
      e.preventDefault();
      if (wordAt(i)) focus(i + 1);
    } else if (e.key === "Enter" && i < WORD_COUNT - 1) {
      e.preventDefault();
      focus(i + 1);
    } else if (e.key === "Backspace" && !fields.current[i]!.read() && i > 0) {
      e.preventDefault();
      focus(i - 1);
    }
  };
  const onPaste = (i: number, e: ClipboardEvent<HTMLElement>) => {
    // A paper typed into a file comes with its numbers: "1. word".
    const words = e.clipboardData.getData("text").split(/[\s\d.,)]+/).filter(Boolean);
    if (words.length < 2) return;
    e.preventDefault();
    words.slice(0, WORD_COUNT - i).forEach((w, k) => fields.current[i + k]!.set(w));
    focus(i + words.length);
  };
  return (
    <>
      <ol className="rec-words">
        {PLACES.map((i) => (
          <li key={i} className="rec-word rec-field" onKeyDown={(e) => onKey(i, e)} onPaste={(e) => onPaste(i, e)}>
            <span className="rec-n">{i + 1}</span>
            <SecretInput
              ref={(h) => {
                fields.current[i] = h;
              }}
              onFilled={(f) => onFilled(i, f)}
              shown
              autoFocus={autoFocus && i === 0}
              disabled={disabled}
              aria-label={t("rec.word", { n: i + 1 })}
            />
          </li>
        ))}
      </ol>
      <p className="rec-count">
        <span role="status">{t("rec.counter", { n: count })}</span> · {t("rec.counterHint")}
      </p>
    </>
  );
}
