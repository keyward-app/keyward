import { expect, it, vi } from "vitest";
import { reportActivity } from "./activity";

it("reports typing, the pointer and scrolling, at most every ten seconds", () => {
  const target = new EventTarget();
  const send = vi.fn();
  let at = 0;
  reportActivity(target, send, () => at);
  expect(send).not.toHaveBeenCalled();

  target.dispatchEvent(new Event("keydown"));
  target.dispatchEvent(new Event("pointermove"));
  at = 9_999;
  target.dispatchEvent(new Event("scroll"));
  expect(send).toHaveBeenCalledTimes(1);

  at = 10_000;
  target.dispatchEvent(new Event("scroll"));
  expect(send).toHaveBeenCalledTimes(2);
});
