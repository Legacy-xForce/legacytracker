import type { RidePlan } from './ride-plan';

export type CalendarRideLeg = 'outbound' | 'return';

export interface CalendarRideLink {
    event: string;
    leg: CalendarRideLeg;
}

const CALENDAR_EVENT_ID = /^[1-9][0-9]{0,15}$/;

export function isCalendarEventId(value: string): boolean {
    return CALENDAR_EVENT_ID.test(value);
}

export function calendarRideLink(query: Record<string, unknown>): CalendarRideLink | null {
    const { event, leg } = query;
    return typeof event === 'string' && isCalendarEventId(event) && (leg === 'outbound' || leg === 'return')
        ? { event, leg }
        : null;
}

export interface CalendarRideDraft {
    title: string;
    address: string | null;
    point: { latitude: number; longitude: number } | null;
    participants: {
        id: number;
        authId: string | null;
        name: string;
        role: 'driver' | 'passenger';
        passengerSeats: number;
        driverId: number | null;
    }[];
}

export interface RideAssignmentChange {
    action: 'add' | 'remove';
    text: string;
}

export function assignmentChanges(
    plan: RidePlan,
    originalCars: string[],
    originalAssignments: Map<string, string>,
    name: (id: string) => string
): RideAssignmentChange[] {
    const drivers = new Set(plan.cars.map((car) => car.driverId));
    const rides = new Map<string, string>();
    for (const car of plan.cars) {
        for (const stop of car.stops) {
            if (stop.type === 'pickup') rides.set(stop.userId, car.driverId);
            for (const passenger of stop.passengerIds) rides.set(passenger, car.driverId);
        }
    }

    const changes: RideAssignmentChange[] = [];
    for (const id of originalCars) {
        if (!drivers.has(id)) changes.push({ action: 'remove', text: `${name(id)}'s car is unused` });
    }
    for (const id of drivers) {
        if (!originalCars.includes(id)) changes.push({ action: 'add', text: `${name(id)} drives` });
    }
    for (const id of new Set([...originalAssignments.keys(), ...rides.keys()])) {
        const before = originalAssignments.get(id);
        const after = rides.get(id);
        if (before === after) continue;
        if (before) changes.push({ action: 'remove', text: `${name(id)} with ${name(before)}` });
        if (after) changes.push({ action: 'add', text: `${name(id)} with ${name(after)}` });
    }
    return changes;
}
