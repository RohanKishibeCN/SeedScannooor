import { describe, expect, it } from "vitest";
import { Semaphore, ShutdownFlag, sleep } from "../src/utils.js";

describe("Semaphore", () => {
  it("rejects non-positive or non-finite limits", () => {
    expect(() => new Semaphore(0)).toThrow();
    expect(() => new Semaphore(-1)).toThrow();
    expect(() => new Semaphore(Number.NaN)).toThrow();
  });

  it("never runs more tasks than the limit and releases on errors", async () => {
    const maxConcurrent = 2;
    const sem = new Semaphore(maxConcurrent);
    let active = 0;
    let peak = 0;

    const tasks = Array.from({ length: 12 }, (_, i) =>
      sem.withLock(async () => {
        active += 1;
        peak = Math.max(peak, active);
        await sleep(5);
        active -= 1;
        if (i === 3) throw new Error("task 3 failed");
        return i;
      }).catch(() => "handled")
    );

    const results = await Promise.all(tasks);
    expect(peak).toBeLessThanOrEqual(maxConcurrent);
    expect(results).toHaveLength(12);
    expect(results[3]).toBe("handled");

    // Lock released cleanly after rejection: still usable
    await expect(sem.withLock(async () => "ok")).resolves.toBe("ok");
  });
});

describe("ShutdownFlag", () => {
  it("starts unset and stays set once requested", () => {
    const flag = new ShutdownFlag();
    expect(flag.isRequested()).toBe(false);
    flag.request();
    expect(flag.isRequested()).toBe(true);
  });
});
