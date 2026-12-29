# Calendar events on the map

Upcoming Legacy Calendar events with a location that can be pinpointed are
drawn on the tracker map. Tapping a pin shows the event's name, the time
until it starts (or ends, once running) and who is coming. On the web the
people list folds away and each attendee is shown as a pill.

## Who sees it

Tracker requests a Calendar access token with `calendar.read` from the
same sign-in grant. Legacy Auth can decline the optional resource without
consuming the refresh token. A refusal from Auth, or a 401/403 from Calendar,
hides the overlay until the session changes.

The overlay is on by default; the button under the map-style and
"my location" buttons hides or shows it, and the choice is remembered on the
phone.

## Where the data comes from

- `GET {calendar}/events?start&end` with `Authorization: Bearer <calendar access token>`,
  from yesterday to 60 days ahead. `/events/upcoming` isn't used because it
  isn't specified to include events already in progress.
- Refetched on sign-in, when the app resumes, when the overlay is turned on,
  and every 5 minutes while signed in.
- "Coming" is the host plus every participant with status `ACCEPTED`.
- Debug builds can point at another calendar with
  `--dart-define=CALENDAR_URL=...`; release builds always use production.

## What is shown, and until when

An event is shown until its `endTime`; with no end time, until midnight (local
time) at the end of the day it starts.

## Placing events

Events carry only a free-text `location`, so it is geocoded with Nominatim
(the same service as place search). Events whose text doesn't resolve are
simply not shown.

- Lookups run one at a time, at least 1.1 s apart (Nominatim's policy).
- Every answer, including "not found", is cached in SharedPreferences, so a
  given text is looked up once. A failed lookup (network) is not cached.
- Note that this sends the event's location text to Nominatim. Storing
  coordinates on the event in Legacy Calendar would avoid that and make
  placement reliable.

## Actions in the details

The sheet in the app and the popup on the web offer the same actions:

- **Go** opens directions in a navigation app. The phone uses its native app
  picker (Google/Waze/Organic Maps, or Apple Maps/Waze/Google Maps on iOS);
  the web opens Apple Maps on Apple devices and Google Maps elsewhere, using
  the event's coordinates when it has them and the location text otherwise.
- **Ride there** / **Ride home** open the group ride planner with the event's
  Legacy Calendar carpool imported for the outbound or return leg. On the web
  this is `/ride?event={id}&leg=outbound|return`; the phone uses the same
  planner as the ride deep link, without needing to be signed in twice.
- **Open in Legacy Calendar** opens `{calendar web app}/event/{id}` in the
  browser (a new tab on the web). The base is the Legacy Calendar *web app*,
  not the API above: `https://legacy-calendar.pages.dev` by default. Change
  it in one place: `AppConstants.calendarWebUrl` in the app (debug builds:
  `--dart-define=CALENDAR_WEB_URL=...`) and `calendarWebUrl` in
  `src/web/src/config.ts` (`VITE_CALENDAR_WEB_URL`).

## Code

`features/calendar/` (provider, marker, details sheet),
`data/network/calendar_service.dart`, `data/network/event_geocoder.dart`,
`data/models/calendar_event.dart`. Tests: `test/calendar_events_test.dart`.
