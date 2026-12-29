import { describe, expect, it } from 'vitest';
import { assignmentChanges, calendarRideLink } from '../lib/calendar-ride';
import type { RideCar, RidePlan, RideStop } from '../lib/ride-plan';

describe('Calendar ride', () => {
    it('only accepts an event id and a supported leg', () => {
        expect(calendarRideLink({ event: '42', leg: 'return' })).toEqual({ event: '42', leg: 'return' });
        expect(calendarRideLink({ event: ['42', '43'], leg: 'return' })).toBeNull();
        expect(calendarRideLink({ event: '42', leg: 'elsewhere' })).toBeNull();
    });

    it('shows unused cars, rider moves and new assignments against Calendar', () => {
        const stop = (type: RideStop['type'], userId: string, passengerIds: string[] = []): RideStop => ({
            type,
            userId,
            label: userId,
            position: { lat: 41, lng: 12 },
            eta: 0,
            legDurationS: 0,
            detourDeltaS: 0,
            source: 'place',
            fixAgeS: null,
            passengerIds
        });
        const car: RideCar = {
            driverId: 'Dee',
            seatsUsed: 2,
            seatsTotal: 3,
            totalDurationS: 1,
            totalDistanceM: 1,
            directDurationS: 1,
            line: [],
            googleMapsUrl: '',
            stops: [stop('pickup', 'Rae'), stop('destination', 'Dee', ['Sam'])]
        };
        const result: RidePlan = {
            direction: 'to_place',
            mode: 'fastest_total',
            departAt: 0,
            placeLabel: 'Venue',
            optimal: true,
            estimated: false,
            warnings: [],
            cars: [car]
        };
        expect(assignmentChanges(result, ['Pat', 'Dee'], new Map([['Rae', 'Pat']]), (id) => id)).toEqual([
            { action: 'remove', text: "Pat's car is unused" },
            { action: 'remove', text: 'Rae with Pat' },
            { action: 'add', text: 'Rae with Dee' },
            { action: 'add', text: 'Sam with Dee' }
        ]);
        expect(
            assignmentChanges(
                result,
                ['Dee'],
                new Map([
                    ['Rae', 'Dee'],
                    ['Sam', 'Dee']
                ]),
                (id) => id
            )
        ).toEqual([]);
    });
});
