import assert from "node:assert/strict";
import { test } from "node:test";

import { KeyedQueue, mapLimit } from "../src/services/concurrency";

test("results keep input order and concurrency stays bounded", async () => {
  let running = 0;
  let peak = 0;
  const out = await mapLimit([1, 2, 3, 4, 5, 6], 2, async (n) => {
    running++;
    peak = Math.max(peak, running);
    await new Promise((resolve) => setTimeout(resolve, 5 - (n % 3)));
    running--;
    return n * 10;
  });
  assert.deepEqual(out, [10, 20, 30, 40, 50, 60]);
  assert.equal(peak, 2);
});

test("an empty list resolves to an empty list", async () => {
  assert.deepEqual(await mapLimit([], 3, async (n: number) => n), []);
});

test("the keyed queue serializes one key but not different keys", async () => {
  const queue = new KeyedQueue();
  const events: string[] = [];
  let releaseFirst!: () => void;

  const first = queue.run("a", async () => {
    events.push("a1 start");
    await new Promise<void>((resolve) => (releaseFirst = resolve));
    events.push("a1 end");
  });
  const second = queue.run("a", async () => {
    events.push("a2 start");
  });
  const other = queue.run("b", async () => {
    events.push("b start");
  });

  await other;
  assert.ok(events.includes("a1 start"));
  assert.ok(events.includes("b start"));
  // The second task on the same key waits for the first.
  assert.ok(!events.includes("a2 start"));

  releaseFirst();
  await Promise.all([first, second]);
  assert.ok(events.indexOf("a1 end") < events.indexOf("a2 start"));
});
