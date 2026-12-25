/// How often the daemon hears that a person is at the window. The shortest
/// automatic lock is a minute, so ten seconds is close enough to it.
const EVERY = 10_000;

const TOUCHES = ["keydown", "pointerdown", "pointermove", "wheel", "scroll"] as const;

/// Tells the daemon a person is using the window. The window's polls do not
/// push automatic locking back, so without this reading or typing would lock
/// the vault under the person's hands.
export function reportActivity(target: EventTarget, send: () => void, now: () => number = Date.now): void {
  let last = -Infinity;
  const touched = () => {
    const at = now();
    if (at - last < EVERY) return;
    last = at;
    send();
  };
  for (const kind of TOUCHES) target.addEventListener(kind, touched, { capture: true, passive: true });
}
