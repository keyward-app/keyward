// An ssh key's fingerprint in the format the person picks: the one `ssh-keygen`
// prints, the MD5 GitLab lists, the SHA-256 as hex. The pick is the window's,
// kept across keys, so a person comparing against a server's list sees every
// key the way that list writes it.
import { useState, type ReactNode } from "react";
import { t } from "../i18n";
import { FINGERPRINT_FORMATS, FingerprintFormat, fingerprintIn } from "../model/ssh";
import "./ssh-key-edit.css";

let picked = FingerprintFormat.Sha256;

/// `copy` makes the row's copy button for the text shown now, whatever the format.
export function FingerprintRow({ sha256, publicKey, editing, copy }: { sha256: string; publicKey: string; editing?: boolean; copy?: (text: string) => ReactNode }) {
  const [format, setFormat] = useState(picked);
  const pick = (f: FingerprintFormat) => {
    picked = f;
    setFormat(f);
  };
  // a format this key cannot be read in (no public half for MD5) falls back to the SHA-256 it always has
  const on = fingerprintIn(format, publicKey, sha256) !== null ? format : FingerprintFormat.Sha256;
  const shown = fingerprintIn(on, publicKey, sha256);
  const can = FINGERPRINT_FORMATS.filter((x) => fingerprintIn(x.format, publicKey, sha256) !== null);
  return (
    <div className={`f fpr${editing ? " fe" : ""}`}>
      <span className="k">{t("field.fingerprint")}</span>
      <span className="v">
        <span className="mono">{shown ?? "—"}</span>
        {can.length > 1 && <span className="fpick" role="group" aria-label={t("ui.fingerprintFormat")}>
          {can.map((x) => (
            <button key={x.format} type="button" className={x.format === on ? "on" : undefined} aria-pressed={x.format === on} title={x.hint} onClick={() => pick(x.format)}>
              {x.name}
            </button>
          ))}
        </span>}
      </span>
      {copy && <span className="fa">{shown && copy(shown)}</span>}
    </div>
  );
}
