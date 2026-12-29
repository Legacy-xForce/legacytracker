/**
 * The group ride solver: who drives, who rides with whom, and in which order
 * each car picks up and drops off. Pure functions over a travel-time matrix,
 * no I/O.
 *
 * The problem, per active car: start at the driver's origin, visit every
 * assigned passenger's pickup before their dropoff, end at the driver's own
 * destination. A car carries at most `seats` passengers (the driver's seat is
 * not counted). Drivers who are not `required` may be left out of the plan and
 * ride as passengers in another car, which is how a carpool gets pruned.
 *
 * It is exact for small groups:
 * - `carCost` is a dynamic programme over each passenger's status (waiting,
 *   on board, delivered) and the last stop, so it finds the best order of a
 *   car's stops, not a heuristic one.
 * - An outer depth-first branch and bound assigns passengers to cars, trying
 *   the cheapest car first, and cuts a branch once its partial objective can no
 *   longer beat the best plan found. Both objectives only grow when a passenger
 *   is added to a car, so a partial plan is a valid lower bound.
 *
 * A time budget makes the answer "best found so far" instead of "best": the
 * result says which one it is.
 */

export type RideMode = "fastest_total" | "balanced_detours";

export interface SolverPerson {
  id: string;
  /** Matrix node where this person is picked up (a driver: where they start). */
  origin: number;
  /** Matrix node where this person is dropped (a driver: where their route ends). */
  destination: number;
  isDriver: boolean;
  /** Drivers: seats besides their own. */
  seats: number;
  /** Drivers: must drive, so they are never left out. */
  required: boolean;
  /** Passengers: index in `people` of the driver they must ride with. */
  pin: number | null;
}

export interface SolverInput {
  people: SolverPerson[];
  /** Seconds between matrix nodes. Need not satisfy the triangle inequality. */
  durations: number[][];
  /** Seconds lost at every stop that is not the end of the route. */
  dwellS: number;
  mode: RideMode;
  /** `balanced_detours`: weight of total time against the longest trip. */
  alpha: number;
  /**
   * How long the search may run after it has a first answer, in milliseconds.
   * 0 means "the first greedy answer only".
   */
  budgetMs: number;
  now?: () => number;
}

export interface CarStop {
  kind: "pickup" | "dropoff";
  /** Index in `people`. */
  person: number;
}

export interface SolvedCar {
  /** Index in `people`. */
  driver: number;
  /** Indices in `people`, in the order they are picked up. */
  passengers: number[];
  stops: CarStop[];
  /** Driving plus stop time, in seconds. */
  durationS: number;
  /**
   * For each entry of `passengers`: how many seconds the car would save if
   * that passenger were not on it.
   */
  riderDetourS: number[];
}

export type SolveFailure =
  "no_driver" | "insufficient_seats" | "pin_infeasible";

export type SolveResult =
  | {
      ok: true;
      cars: SolvedCar[];
      objective: number;
      /** False when the time budget ran out before the search finished. */
      optimal: boolean;
      /** Search nodes visited, for benchmarks and tests. */
      explored: number;
    }
  | { ok: false; reason: SolveFailure };

/** Most passengers one car may carry; the per-car programme is 3^k. */
export const MAX_CAR_PASSENGERS = 8;

const EPSILON = 1e-9;

/** The objective of a set of car durations. */
export function objectiveOf(
  durations: readonly number[],
  mode: RideMode,
  alpha: number,
): number {
  let sum = 0;
  let max = 0;
  for (const duration of durations) {
    sum += duration;
    if (duration > max) max = duration;
  }
  return mode === "fastest_total" ? sum : alpha * sum + (1 - alpha) * max;
}

/**
 * Shortest travel times through the matrix, so a direct hop is never slower
 * than a detour through another node. Road data from a routing engine is close
 * to this already; the bound in the search relies on it.
 */
export function closure(durations: number[][]): number[][] {
  const n = durations.length;
  const d = durations.map((row) => row.slice());
  for (let k = 0; k < n; k++) {
    for (let i = 0; i < n; i++) {
      const dik = d[i][k];
      for (let j = 0; j < n; j++) {
        const through = dik + d[k][j];
        if (through < d[i][j]) d[i][j] = through;
      }
    }
  }
  return d;
}

export function solveRides(input: SolverInput): SolveResult {
  const { people, mode, alpha } = input;
  const now = input.now ?? (() => performance.now());
  const n = people.length;
  const drivers = people.flatMap((p, i) => (p.isDriver ? [i] : []));
  if (drivers.length === 0) return { ok: false, reason: "no_driver" };

  const maxSeats = Math.max(...drivers.map((d) => people[d].seats));
  if (maxSeats > MAX_CAR_PASSENGERS) {
    throw new RangeError(
      `A car carries at most ${MAX_CAR_PASSENGERS} passengers`,
    );
  }

  // A pin makes its driver required and must fit that driver's seats.
  const required = new Set(drivers.filter((d) => people[d].required));
  const pinned = new Map<number, number>();
  for (let i = 0; i < n; i++) {
    const pin = people[i].pin;
    if (people[i].isDriver || pin === null) continue;
    if (!people[pin]?.isDriver) return { ok: false, reason: "pin_infeasible" };
    pinned.set(pin, (pinned.get(pin) ?? 0) + 1);
    required.add(pin);
  }
  for (const [driver, count] of pinned) {
    if (count > people[driver].seats)
      return { ok: false, reason: "pin_infeasible" };
  }
  const nonDrivers = n - drivers.length;
  const totalSeats = drivers.reduce((sum, d) => sum + people[d].seats, 0);
  if (totalSeats < nonDrivers)
    return { ok: false, reason: "insufficient_seats" };

  const D = closure(input.durations);
  const origin = people.map((p) => p.origin);
  const destination = people.map((p) => p.destination);

  // ---- one car: the best order of its stops -------------------------------

  const maxK = Math.min(maxSeats, n - 1);
  const pow3 = [1];
  for (let i = 1; i <= maxK; i++) pow3.push(pow3[i - 1] * 3);
  const scratchSize = pow3[maxK] * (2 * maxK + 1);
  const dp = new Float64Array(scratchSize);
  const parent = new Int32Array(scratchSize);
  const digit = new Int32Array(maxK + 1);
  const dwell = input.dwellS;

  interface CarPlan {
    cost: number;
    stops: CarStop[];
  }

  function planCar(driver: number, mask: number, wantStops: boolean): CarPlan {
    const start = origin[driver];
    const end = destination[driver];
    const members: number[] = [];
    for (let i = 0; i < n; i++) if (mask & (1 << i)) members.push(i);
    const k = members.length;
    if (k === 0) {
      return { cost: start === end ? 0 : D[start][end], stops: [] };
    }
    const L = 2 * k + 1;
    const startEvent = 2 * k;
    const states = pow3[k];
    const nodeOf = (event: number): number =>
      event === startEvent
        ? start
        : event & 1
          ? destination[members[event >> 1]]
          : origin[members[event >> 1]];

    dp.fill(Infinity, 0, states * L);
    dp[startEvent] = 0;
    for (let state = 0; state < states; state++) {
      let rest = state;
      for (let j = 0; j < k; j++) {
        digit[j] = rest % 3;
        rest = (rest - digit[j]) / 3;
      }
      for (let last = 0; last < L; last++) {
        const here = dp[state * L + last];
        if (here === Infinity) continue;
        const from = nodeOf(last);
        for (let j = 0; j < k; j++) {
          if (digit[j] === 2) continue;
          const event = 2 * j + digit[j];
          const to = nodeOf(event);
          const step = from === to ? 0 : D[from][to] + (to === end ? 0 : dwell);
          const index = (state + pow3[j]) * L + event;
          const total = here + step;
          if (total < dp[index]) {
            dp[index] = total;
            parent[index] = last;
          }
        }
      }
    }

    const done = (states - 1) * L;
    let best = Infinity;
    let bestLast = -1;
    for (let last = 0; last < L - 1; last++) {
      const from = nodeOf(last);
      const total = dp[done + last] + (from === end ? 0 : D[from][end]);
      if (total < best) {
        best = total;
        bestLast = last;
      }
    }
    if (!wantStops) return { cost: best, stops: [] };

    const stops: CarStop[] = [];
    let state = states - 1;
    let last = bestLast;
    while (last !== startEvent) {
      const j = last >> 1;
      stops.push({ kind: last & 1 ? "dropoff" : "pickup", person: members[j] });
      const before = parent[state * L + last];
      state -= pow3[j];
      last = before;
    }
    stops.reverse();
    return { cost: best, stops };
  }

  const largeGroup = n > 15;
  const denseMemo = new Map<number, Float64Array>();
  const sparseMemo = new Map<number, Map<number, number>>();
  function carCost(driver: number, mask: number): number {
    if (largeGroup) {
      let table = sparseMemo.get(driver);
      if (!table) {
        table = new Map();
        sparseMemo.set(driver, table);
      }
      const cached = table.get(mask);
      if (cached !== undefined) return cached;
      const cost = planCar(driver, mask, false).cost;
      table.set(mask, cost);
      return cost;
    }
    let table = denseMemo.get(driver);
    if (!table) {
      table = new Float64Array(1 << n).fill(NaN);
      denseMemo.set(driver, table);
    }
    const cached = table[mask];
    if (cached === cached) return cached;
    return (table[mask] = planCar(driver, mask, false).cost);
  }

  // ---- the assignment search ----------------------------------------------

  const startedAt = now();
  let explored = 0;
  let timedOut = false;
  let best: {
    objective: number;
    cars: { driver: number; mask: number }[];
  } | null = null;

  if (largeGroup) {
    // All offered cars together are feasible once the pinned riders have seats.
    // Seed a complete plan before spending the budget on driver subsets.
    const cars = drivers.map((driver) => ({ driver, mask: 0 }));
    const remaining = drivers.map((driver) => people[driver].seats);
    const direct = drivers.map((driver) => carCost(driver, 0));
    const riders = people.flatMap((person, index) =>
      person.isDriver ? [] : [index],
    );
    for (const rider of riders) {
      const pin = people[rider].pin;
      if (pin === null) continue;
      const car = drivers.indexOf(pin);
      cars[car].mask |= 1 << rider;
      remaining[car]--;
    }
    for (const rider of riders) {
      if (people[rider].pin !== null) continue;
      let chosen = -1;
      let cheapest = Infinity;
      for (let car = 0; car < cars.length; car++) {
        if (remaining[car] === 0) continue;
        const cost = carCost(cars[car].driver, 1 << rider) - direct[car];
        if (
          chosen < 0 ||
          cost < cheapest ||
          (cost === cheapest && remaining[car] > remaining[chosen])
        ) {
          chosen = car;
          cheapest = cost;
        }
      }
      cars[chosen].mask |= 1 << rider;
      remaining[chosen]--;
    }
    best = {
      objective: objectiveOf(
        cars.map(({ driver, mask }) => carCost(driver, mask)),
        mode,
        alpha,
      ),
      cars,
    };
  }

  const driverIndexOf = new Map(drivers.map((d, i) => [d, i] as const));
  const subsetCount = 1 << drivers.length;
  // Fewer cars first: the usual winner, and it seeds a tight bound.
  const subsets: number[] = [];
  for (let s = 1; s < subsetCount; s++) {
    let ok = true;
    for (const d of required)
      if (!(s & (1 << driverIndexOf.get(d)!))) ok = false;
    if (ok) subsets.push(s);
  }
  const popcount = (x: number): number => {
    let c = 0;
    for (; x; x &= x - 1) c++;
    return c;
  };
  subsets.sort((a, b) => popcount(a) - popcount(b) || a - b);

  for (const subset of subsets) {
    if (largeGroup && now() - startedAt > input.budgetMs) timedOut = true;
    if (timedOut) break;
    const active = drivers.filter((_, i) => subset & (1 << i));
    const passengers = people.flatMap((_, i) =>
      active.includes(i) ? [] : [i],
    );
    const seats = active.reduce((sum, d) => sum + people[d].seats, 0);
    if (seats < passengers.length) continue;

    const masks = active.map(() => 0);
    const counts = active.map(() => 0);
    const costs = active.map((d) => carCost(d, 0));

    // Pinned passengers first (no choice), then the ones whose cheapest car is
    // the most expensive: the hard placements decide the bound early.
    const solo = (p: number): number =>
      Math.min(...active.map((d) => carCost(d, 1 << p) - carCost(d, 0)));
    const difficulty = new Map(passengers.map((p) => [p, solo(p)] as const));
    const order = passengers.slice().sort((a, b) => {
      const pa = people[a].pin === null ? 1 : 0;
      const pb = people[b].pin === null ? 1 : 0;
      return pa - pb || difficulty.get(b)! - difficulty.get(a)! || a - b;
    });
    // Seats left across every car, to cut a branch that can no longer seat
    // everyone (pins and the cars already full make that possible).
    let freeSeats = seats;

    const visit = (index: number): void => {
      explored++;
      if (
        best !== null &&
        (largeGroup || (explored & 127) === 0) &&
        now() - startedAt > input.budgetMs
      ) {
        timedOut = true;
      }
      if (timedOut) return;
      if (index === order.length) {
        const objective = objectiveOf(costs, mode, alpha);
        if (best === null || objective < best.objective - EPSILON) {
          best = {
            objective,
            cars: active.map((driver, c) => ({ driver, mask: masks[c] })),
          };
        }
        return;
      }
      if (freeSeats < order.length - index) return;

      const p = order[index];
      const pin = people[p].pin;
      const options: { car: number; cost: number; objective: number }[] = [];
      for (let c = 0; c < active.length; c++) {
        if (pin !== null && active[c] !== pin) continue;
        if (counts[c] >= people[active[c]].seats) continue;
        const cost = carCost(active[c], masks[c] | (1 << p));
        const before = costs[c];
        costs[c] = cost;
        const objective = objectiveOf(costs, mode, alpha);
        costs[c] = before;
        options.push({ car: c, cost, objective });
      }
      options.sort((a, b) => a.objective - b.objective || a.car - b.car);
      for (const option of options) {
        if (best !== null && option.objective >= best.objective - EPSILON)
          break;
        const c = option.car;
        const before = costs[c];
        masks[c] |= 1 << p;
        counts[c]++;
        costs[c] = option.cost;
        freeSeats--;
        visit(index + 1);
        freeSeats++;
        costs[c] = before;
        counts[c]--;
        masks[c] &= ~(1 << p);
        if (timedOut) return;
      }
    };
    visit(0);
  }

  const found = best as {
    objective: number;
    cars: { driver: number; mask: number }[];
  } | null;
  if (found === null) return { ok: false, reason: "insufficient_seats" };

  const cars: SolvedCar[] = found.cars.map(({ driver, mask }) => {
    const plan = planCar(driver, mask, true);
    const passengers = plan.stops
      .filter((stop) => stop.kind === "pickup")
      .map((stop) => stop.person);
    return {
      driver,
      passengers,
      stops: plan.stops,
      durationS: plan.cost,
      riderDetourS: passengers.map(
        (p) => plan.cost - carCost(driver, mask & ~(1 << p)),
      ),
    };
  });
  return {
    ok: true,
    cars,
    objective: found.objective,
    optimal: !timedOut,
    explored,
  };
}
