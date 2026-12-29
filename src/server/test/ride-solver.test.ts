import assert from "node:assert/strict";
import { describe, it } from "node:test";

import {
  closure,
  objectiveOf,
  solveRides,
  type RideMode,
  type SolverInput,
  type SolverPerson,
  type SolveResult,
} from "../src/services/ride-solver";

// Nodes sit on a plane; a drive takes as many seconds as the straight distance.
type Point = [number, number];

function matrixOf(points: Point[]): number[][] {
  return points.map(([ax, ay]) =>
    points.map(([bx, by]) => Math.hypot(ax - bx, ay - by)),
  );
}

function person(
  id: string,
  origin: number,
  destination: number,
  extra: Partial<SolverPerson> = {},
): SolverPerson {
  return {
    id,
    origin,
    destination,
    isDriver: false,
    seats: 0,
    required: false,
    pin: null,
    ...extra,
  };
}

const driver = (
  id: string,
  origin: number,
  destination: number,
  seats: number,
  extra: Partial<SolverPerson> = {},
) => person(id, origin, destination, { isDriver: true, seats, ...extra });

function solve(
  people: SolverPerson[],
  points: Point[],
  overrides: Partial<SolverInput> = {},
): SolveResult {
  return solveRides({
    people,
    durations: matrixOf(points),
    dwellS: 0,
    mode: "fastest_total",
    alpha: 0.6,
    budgetMs: 10_000,
    ...overrides,
  });
}

function ok(result: SolveResult) {
  assert.equal(result.ok, true, JSON.stringify(result));
  if (!result.ok) throw new Error("unreachable");
  return result;
}

const ids = (people: SolverPerson[], indices: number[]) =>
  indices.map((i) => people[i].id);

describe("a single car", () => {
  // A line: driver at 0, riders at 2 and 5, the cabin at 10.
  const points: Point[] = [
    [0, 0],
    [2, 0],
    [5, 0],
    [10, 0],
  ];

  it("picks up on the way and arrives together", () => {
    const people = [driver("d", 0, 3, 3), person("a", 1, 3), person("b", 2, 3)];
    const result = ok(solve(people, points));
    assert.equal(result.cars.length, 1);
    assert.equal(result.cars[0].durationS, 10);
    assert.deepEqual(ids(people, result.cars[0].passengers), ["a", "b"]);
    assert.equal(result.optimal, true);
  });

  it("charges nothing for riders who are already on the way", () => {
    const people = [driver("d", 0, 3, 3), person("a", 1, 3)];
    const result = ok(solve(people, points));
    assert.deepEqual(result.cars[0].riderDetourS, [0]);
  });

  it("charges a rider who is off the route", () => {
    const off: Point[] = [
      [0, 0],
      [5, 4],
      [10, 0],
    ];
    const people = [driver("d", 0, 2, 3), person("a", 1, 2)];
    const result = ok(solve(people, off));
    // 0→(5,4)→(10,0) is 2·√41 against 10 direct.
    assert.ok(
      Math.abs(result.cars[0].riderDetourS[0] - (2 * Math.sqrt(41) - 10)) <
        1e-9,
    );
  });

  it("counts a stop's dwell time, but not at the end of the route", () => {
    const people = [driver("d", 0, 3, 3), person("a", 1, 3)];
    const result = ok(solve(people, points, { dwellS: 60 }));
    assert.equal(result.cars[0].durationS, 10 + 60);
  });

  it("never drops someone before picking them up", () => {
    // The driver starts past the rider, so the rider is behind on the road.
    const p: Point[] = [
      [0, 0],
      [8, 0],
      [10, 0],
      [3, 0],
    ];
    const people = [
      driver("d", 1, 2, 2),
      person("a", 0, 3), // picked at 0, dropped at 3
      person("b", 3, 0), // picked at 3, dropped at 0
    ];
    const result = ok(solve(people, p));
    const seen = new Set<number>();
    for (const stop of result.cars[0].stops) {
      if (stop.kind === "pickup") seen.add(stop.person);
      else assert.ok(seen.has(stop.person), "dropoff before pickup");
    }
    assert.equal(result.cars[0].stops.length, 4);
  });

  it("adds a stop for a rider dropped somewhere else", () => {
    const people = [
      driver("d", 0, 3, 3),
      person("a", 1, 3),
      person("b", 2, 1), // dropped back at node 1
    ];
    const result = ok(solve(people, points));
    const kinds = result.cars[0].stops.map(
      (s) => `${s.kind}:${people[s.person].id}`,
    );
    assert.ok(kinds.indexOf("pickup:b") < kinds.indexOf("dropoff:b"));
    assert.equal(kinds.length, 4);
  });
});

describe("seats", () => {
  const points: Point[] = [
    [0, 0],
    [1, 0],
    [2, 0],
    [3, 0],
    [10, 0],
  ];

  it("refuses more riders than seats", () => {
    const people = [driver("d", 0, 4, 1), person("a", 1, 4), person("b", 2, 4)];
    assert.deepEqual(solve(people, points), {
      ok: false,
      reason: "insufficient_seats",
    });
  });

  it("does not count the driver's own seat against the riders", () => {
    const people = [driver("d", 0, 4, 2), person("a", 1, 4), person("b", 2, 4)];
    assert.equal(ok(solve(people, points)).cars[0].passengers.length, 2);
  });

  it("uses a second car when the first is full", () => {
    const people = [
      driver("d1", 0, 4, 1),
      driver("d2", 3, 4, 1),
      person("a", 1, 4),
      person("b", 2, 4),
    ];
    const result = ok(solve(people, points));
    assert.equal(result.cars.length, 2);
    for (const car of result.cars) assert.equal(car.passengers.length, 1);
  });

  it("fails without any driver", () => {
    assert.deepEqual(solve([person("a", 0, 1)], points), {
      ok: false,
      reason: "no_driver",
    });
  });
});

describe("leaving drivers out", () => {
  // Two neighbours both drive to the cabin; one car holds them both.
  const points: Point[] = [
    [0, 0],
    [1, 0],
    [20, 0],
  ];

  it("prunes a driver whose car is not needed", () => {
    const people = [driver("d1", 0, 2, 3), driver("d2", 1, 2, 3)];
    const result = ok(solve(people, points));
    assert.equal(result.cars.length, 1);
    assert.deepEqual(result.cars[0].passengers.length, 1);
  });

  it("keeps a required driver behind the wheel", () => {
    const people = [
      driver("d1", 0, 2, 3),
      driver("d2", 1, 2, 3, { required: true }),
    ];
    const result = ok(solve(people, points));
    assert.equal(result.cars.length, 1);
    assert.equal(people[result.cars[0].driver].id, "d2");
  });

  it("keeps both cars when everyone is required", () => {
    const people = [
      driver("d1", 0, 2, 3, { required: true }),
      driver("d2", 1, 2, 3, { required: true }),
    ];
    assert.equal(ok(solve(people, points)).cars.length, 2);
  });

  it("does not leave a driver out when the other car cannot seat them", () => {
    const people = [driver("d1", 0, 2, 0), driver("d2", 1, 2, 0)];
    assert.equal(ok(solve(people, points)).cars.length, 2);
  });
});

describe("pinned riders", () => {
  // Riders a and b are both next to d1, but a is locked to d2.
  const points: Point[] = [
    [0, 0],
    [1, 0],
    [2, 0],
    [40, 0],
    [60, 0],
  ];

  it("honours the pin even when it costs more", () => {
    const people = [
      driver("d1", 0, 4, 2),
      driver("d2", 3, 4, 2),
      person("a", 1, 4, { pin: 1 }),
      person("b", 2, 4),
    ];
    const result = ok(solve(people, points));
    const d2 = result.cars.find((car) => people[car.driver].id === "d2");
    assert.ok(d2, "the pinned driver is on the road");
    assert.ok(ids(people, d2.passengers).includes("a"));
  });

  it("makes a pinned driver required", () => {
    const people = [
      driver("d1", 0, 4, 2),
      driver("d2", 1, 4, 2),
      person("a", 2, 4, { pin: 1 }),
    ];
    const result = ok(solve(people, points));
    assert.deepEqual(
      result.cars.map((car) => people[car.driver].id),
      ["d2"],
    );
  });

  it("is infeasible when more riders are pinned than the car holds", () => {
    const people = [
      driver("d1", 0, 4, 1),
      driver("d2", 3, 4, 2),
      person("a", 1, 4, { pin: 0 }),
      person("b", 2, 4, { pin: 0 }),
    ];
    assert.deepEqual(solve(people, points), {
      ok: false,
      reason: "pin_infeasible",
    });
  });

  it("is infeasible when the pin is not a driver", () => {
    const people = [
      driver("d1", 0, 4, 2),
      person("a", 1, 4, { pin: 2 }),
      person("b", 2, 4),
    ];
    assert.deepEqual(solve(people, points), {
      ok: false,
      reason: "pin_infeasible",
    });
  });
});

describe("the trip home", () => {
  // Everyone starts at the cabin (node 0); homes lie along a road, nearest first.
  const points: Point[] = [
    [0, 0],
    [10, 0],
    [20, 0],
    [30, 0],
    [40, 0],
  ];

  it("drops each rider at their own home, nearest first", () => {
    const people = [
      driver("d", 0, 4, 3, { required: true }), // lives farthest
      person("a", 0, 1),
      person("b", 0, 2),
      person("c", 0, 3),
    ];
    const result = ok(solve(people, points));
    assert.equal(result.cars.length, 1);
    const drops = result.cars[0].stops
      .filter((s) => s.kind === "dropoff")
      .map((s) => people[s.person].id);
    assert.deepEqual(drops, ["a", "b", "c"]);
    assert.equal(result.cars[0].durationS, 40);
  });

  it("picking everyone up at the same place costs nothing", () => {
    const people = [
      driver("d", 0, 1, 3, { required: true }),
      person("a", 0, 1),
      person("b", 0, 1),
    ];
    const result = ok(solve(people, points));
    assert.equal(result.cars[0].durationS, 10);
    assert.deepEqual(result.cars[0].riderDetourS, [0, 0]);
  });

  it("splits the group between two roads", () => {
    const fork: Point[] = [
      [0, 0],
      [30, 0],
      [-30, 0],
      [31, 0],
      [-31, 0],
    ];
    const people = [
      driver("east", 0, 3, 3, { required: true }),
      driver("west", 0, 4, 3, { required: true }),
      person("a", 0, 1),
      person("b", 0, 2),
    ];
    const result = ok(solve(people, fork));
    for (const car of result.cars) {
      const own = people[car.driver].id;
      const rider = people[car.passengers[0]].id;
      assert.equal(own === "east" ? "a" : "b", rider);
    }
  });
});

describe("the two objectives", () => {
  // The cabin is at (0,0). d1 lives east, d2 west; riders sit at each end.
  const points: Point[] = [
    [10, 0], // 0: d1 start
    [-10, 0], // 1: d2 start
    [0, 0], // 2: the cabin
    [12, 0], // 3: rider a, beyond d1
    [-12, 0], // 4: rider b, beyond d2
  ];
  const people = (): SolverPerson[] => [
    driver("d1", 0, 2, 2),
    driver("d2", 1, 2, 2),
    person("a", 3, 2),
    person("b", 4, 2),
  ];

  it("fastest_total can use one car where balanced_detours splits the ride", () => {
    const fast = ok(solve(people(), points, { mode: "fastest_total" }));
    const balanced = ok(
      solve(people(), points, { mode: "balanced_detours", alpha: 0.2 }),
    );
    const sum = (cars: { durationS: number }[]) =>
      cars.reduce((s, c) => s + c.durationS, 0);
    const longest = (cars: { durationS: number }[]) =>
      Math.max(...cars.map((c) => c.durationS));
    assert.ok(sum(fast.cars) <= sum(balanced.cars) + 1e-9);
    assert.ok(longest(balanced.cars) <= longest(fast.cars) + 1e-9);
    assert.equal(balanced.cars.length, 2);
  });

  it("alpha = 1 behaves like fastest_total", () => {
    const fast = ok(solve(people(), points, { mode: "fastest_total" }));
    const same = ok(
      solve(people(), points, { mode: "balanced_detours", alpha: 1 }),
    );
    assert.ok(Math.abs(fast.objective - same.objective) < 1e-9);
  });

  it("scores a plan as alpha·total + (1−alpha)·longest", () => {
    assert.equal(objectiveOf([10, 30], "fastest_total", 0.6), 40);
    assert.ok(
      Math.abs(
        objectiveOf([10, 30], "balanced_detours", 0.6) - (0.6 * 40 + 0.4 * 30),
      ) < 1e-12,
    );
  });
});

describe("the matrix", () => {
  it("closes a matrix so a hop is never slower than going around", () => {
    const m = closure([
      [0, 100, 1],
      [100, 0, 1],
      [1, 1, 0],
    ]);
    assert.equal(m[0][1], 2);
  });

  it("does not change the input", () => {
    const input = [
      [0, 100, 1],
      [100, 0, 1],
      [1, 1, 0],
    ];
    closure(input);
    assert.equal(input[0][1], 100);
  });
});

// ---- exactness: compare with brute force on random small groups -----------

function mulberry32(seed: number): () => number {
  let a = seed;
  return () => {
    a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

/** Cheapest order of one car's stops, by trying every valid order. */
function bruteCar(
  D: number[][],
  dwell: number,
  start: number,
  end: number,
  riders: { origin: number; destination: number }[],
): number {
  const k = riders.length;
  let best = Infinity;
  const picked = new Array<boolean>(k).fill(false);
  const dropped = new Array<boolean>(k).fill(false);
  const go = (at: number, cost: number, remaining: number): void => {
    if (cost >= best) return;
    if (remaining === 0) {
      const total = cost + (at === end ? 0 : D[at][end]);
      if (total < best) best = total;
      return;
    }
    const hop = (to: number) =>
      at === to ? 0 : D[at][to] + (to === end ? 0 : dwell);
    for (let i = 0; i < k; i++) {
      if (!picked[i]) {
        picked[i] = true;
        go(riders[i].origin, cost + hop(riders[i].origin), remaining - 1);
        picked[i] = false;
      } else if (!dropped[i]) {
        dropped[i] = true;
        go(
          riders[i].destination,
          cost + hop(riders[i].destination),
          remaining - 1,
        );
        dropped[i] = false;
      }
    }
  };
  go(start, 0, 2 * k);
  return best;
}

/** The best plan over every driver subset and every assignment. */
function bruteForce(
  people: SolverPerson[],
  D: number[][],
  dwell: number,
  mode: RideMode,
  alpha: number,
): number {
  const drivers = people.flatMap((p, i) => (p.isDriver ? [i] : []));
  const mustDrive = new Set(drivers.filter((d) => people[d].required));
  for (const p of people)
    if (!p.isDriver && p.pin !== null) mustDrive.add(p.pin);
  let best = Infinity;
  for (let s = 1; s < 1 << drivers.length; s++) {
    const active = drivers.filter((_, i) => s & (1 << i));
    if ([...mustDrive].some((d) => !active.includes(d))) continue;
    const riders = people.flatMap((_, i) => (active.includes(i) ? [] : [i]));
    const assign = new Array<number>(riders.length).fill(0);
    const go = (i: number): void => {
      if (i === riders.length) {
        const costs = active.map((d, c) => {
          const mine = riders
            .filter((_, r) => assign[r] === c)
            .map((r) => people[r]);
          return bruteCar(
            D,
            dwell,
            people[d].origin,
            people[d].destination,
            mine,
          );
        });
        best = Math.min(best, objectiveOf(costs, mode, alpha));
        return;
      }
      for (let c = 0; c < active.length; c++) {
        const pin = people[riders[i]].pin;
        if (pin !== null && active[c] !== pin) continue;
        const load = assign.slice(0, i).filter((a) => a === c).length;
        if (load >= people[active[c]].seats) continue;
        assign[i] = c;
        go(i + 1);
      }
    };
    go(0);
  }
  return best;
}

describe("exactness", () => {
  for (const mode of ["fastest_total", "balanced_detours"] as const) {
    it(`${mode} matches brute force on random groups`, () => {
      const random = mulberry32(mode === "fastest_total" ? 7 : 11);
      let compared = 0;
      for (let round = 0; round < 60; round++) {
        const nodeCount = 4 + Math.floor(random() * 5);
        const points: Point[] = Array.from({ length: nodeCount }, () => [
          Math.floor(random() * 30),
          Math.floor(random() * 30),
        ]);
        const pick = () => Math.floor(random() * nodeCount);
        const size = 2 + Math.floor(random() * 4); // 2..5 people
        const driverCount =
          1 + Math.floor(random() * Math.min(3, size - 1) || 1);
        const people: SolverPerson[] = [];
        for (let i = 0; i < size; i++) {
          if (i < driverCount) {
            people.push(
              driver(`d${i}`, pick(), pick(), 1 + Math.floor(random() * 3), {
                required: random() < 0.3,
              }),
            );
          } else {
            people.push(person(`p${i}`, pick(), pick()));
          }
        }
        const durations = matrixOf(points);
        const dwell = random() < 0.5 ? 0 : 20;
        const alpha = 0.6;
        const result = solveRides({
          people,
          durations,
          dwellS: dwell,
          mode,
          alpha,
          budgetMs: 60_000,
        });
        const expected = bruteForce(
          people,
          closure(durations),
          dwell,
          mode,
          alpha,
        );
        if (expected === Infinity) {
          assert.equal(result.ok, false, `round ${round} should be infeasible`);
          continue;
        }
        assert.equal(result.ok, true, `round ${round} should be feasible`);
        if (result.ok) {
          assert.ok(
            Math.abs(result.objective - expected) < 1e-6,
            `round ${round}: solver ${result.objective} vs brute force ${expected}`,
          );
          assert.equal(result.optimal, true);
          // The reported cars add up to the reported objective.
          const rebuilt = objectiveOf(
            result.cars.map((c) => c.durationS),
            mode,
            alpha,
          );
          assert.ok(Math.abs(rebuilt - result.objective) < 1e-6);
        }
        compared++;
      }
      assert.ok(compared > 30, `only ${compared} feasible rounds compared`);
    });
  }
});

describe("the time budget", () => {
  it("returns the best plan found so far, marked as not optimal", () => {
    const random = mulberry32(3);
    const points: Point[] = Array.from({ length: 24 }, () => [
      Math.floor(random() * 60),
      Math.floor(random() * 60),
    ]);
    const people: SolverPerson[] = [];
    for (let i = 0; i < 4; i++)
      people.push(driver(`d${i}`, i, 23, 4, { required: true }));
    for (let i = 4; i < 16; i++) people.push(person(`p${i}`, i, 23));
    let clock = 0;
    const result = ok(
      solveRides({
        people,
        durations: matrixOf(points),
        dwellS: 60,
        mode: "balanced_detours",
        alpha: 0.6,
        budgetMs: 5,
        // Every look at the clock costs 1 ms, so the budget runs out quickly.
        now: () => (clock += 1),
      }),
    );
    assert.equal(result.optimal, false);
    assert.equal(
      result.cars.reduce((n, c) => n + c.passengers.length, 0),
      12,
    );
  });
});

describe("speed", () => {
  // Real wall-clock time. `npm test` runs files in parallel, so a busy CPU can
  // eat the default 15 ms budget: exactness is therefore checked with a budget
  // that cannot run out, and the time ceiling is about ten times what a laptop
  // needs. An accidental return to brute force (seconds) still fails.
  function group(drivers: number, seats: number, riders: number, seed: number) {
    const random = mulberry32(seed);
    const n = drivers + riders + 1;
    const points: Point[] = Array.from({ length: n }, () => [
      random() * 80_000,
      random() * 80_000,
    ]);
    const durations = matrixOf(points).map((row) => row.map((m) => m / 12));
    const people: SolverPerson[] = [];
    for (let i = 0; i < drivers; i++)
      people.push(driver(`d${i}`, i, n - 1, seats));
    for (let i = 0; i < riders; i++)
      people.push(person(`p${i}`, drivers + i, n - 1));
    return { people, durations };
  }

  for (const mode of ["fastest_total", "balanced_detours"] as const) {
    it(`${mode}: 4 cars of 4 seats and 11 riders is solved exactly, fast`, () => {
      for (let seed = 1; seed <= 4; seed++) {
        const { people, durations } = group(4, 4, 11, seed);
        const started = performance.now();
        const result = ok(
          solveRides({
            people,
            durations,
            dwellS: 60,
            mode,
            alpha: 0.6,
            budgetMs: 10_000,
          }),
        );
        const took = performance.now() - started;
        assert.equal(result.optimal, true, `seed ${seed}`);
        assert.ok(took < 500, `seed ${seed} took ${took.toFixed(0)} ms`);
      }
    });

    it(`${mode}: 25 people get a complete feasible plan when the search runs out of time`, () => {
      const { people, durations } = group(5, 8, 20, 19);
      people[0].required = true;
      people[24].pin = 0;
      let clock = 0;
      const result = ok(
        solveRides({
          people,
          durations,
          dwellS: 60,
          mode,
          alpha: 0.6,
          budgetMs: 1,
          now: () => (clock += 2),
        }),
      );
      assert.equal(result.optimal, false);
      assert.ok(
        result.cars.find((car) => car.driver === 0)?.passengers.includes(24),
      );
      const placed = result.cars.flatMap((car) => {
        assert.ok(car.passengers.length <= people[car.driver].seats);
        return [car.driver, ...car.passengers];
      });
      assert.deepEqual(
        placed.sort((a, b) => a - b),
        Array.from({ length: 25 }, (_, i) => i),
      );
    });

    it(`${mode}: an oversized group stops at the budget and still places everyone`, () => {
      const { people, durations } = group(4, 6, 10, 1);
      const started = performance.now();
      const result = ok(
        solveRides({
          people,
          durations,
          dwellS: 60,
          mode,
          alpha: 0.6,
          budgetMs: 15,
        }),
      );
      assert.ok(performance.now() - started < 1000);
      // All 14 people are placed: a car's driver plus its passengers, where a
      // driver who was left out counts as a passenger.
      assert.equal(
        result.cars.reduce((n, c) => n + 1 + c.passengers.length, 0),
        14,
      );
    });
  }
});
