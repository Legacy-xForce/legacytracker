// The public API reference rendered at /docs with Scalar. This is the OpenAPI
// document the page consumes; keep it in step with the server routes and
// src/server/README.md when an endpoint changes.

const iso = '2026-10-20T08:15:00.000Z';
const userId = '01a15968-64aa-707d-8904-a6a408611289';
const otherUserId = '22222222-2222-4222-8222-222222222222';
const profilePictureUrl = `https://auth.legacy-group.tech/auth/profile-picture/${userId}`;

const rosterEntry = {
    user_id: userId,
    username: 'alice',
    profile_picture_url: profilePictureUrl,
    sharing: true,
    latitude: 45.0703,
    longitude: 7.6869,
    speed: 0,
    heading: null,
    recorded_at: iso,
    here_since: '2026-10-20T07:40:12.000Z',
    battery_level: 81,
    is_charging: false,
    app_version: '1.9.2',
    tracking_issues: [],
    home_checkpoint_id: '6a0c7f7e-3d8b-4a54-9d0e-55f6f1f0c2b1',
    last_seen_at: iso
};

const rideRequestExample = {
    trip: {
        direction: 'to_place',
        place: { checkpoint_id: '6a0c7f7e-3d8b-4a54-9d0e-55f6f1f0c2b1', label: 'Lakeside Cabin' },
        depart_at: '2026-10-20T19:30:00.000Z'
    },
    mode: 'balanced_detours',
    alpha: 0.6,
    participants: [
        { user_id: userId, role: 'driver', passenger_seats: 3 },
        { user_id: otherUserId, role: 'passenger', origin: { source: 'home' } }
    ]
};

const savedRideExample = { id: '85727010-10b1-42b0-8d86-289198fce8e7', name: 'Lakeside Cabin' };
const savedRideSetupExample = {
    trip: rideRequestExample.trip,
    mode: rideRequestExample.mode,
    participants: rideRequestExample.participants
};
const savedRideBody = {
    required: true,
    description:
        'The setup uses the ride planner request fields. A draft can have a null place and an empty participant list.',
    content: {
        'application/json': {
            schema: {
                type: 'object',
                required: ['name', 'setup'],
                properties: {
                    name: { type: 'string', minLength: 1, maxLength: 80 },
                    setup: { type: 'object' }
                }
            },
            example: { name: savedRideExample.name, setup: savedRideSetupExample }
        }
    }
};

const rideResponseExample = {
    direction: 'to_place',
    mode: 'balanced_detours',
    depart_at: '2026-10-20T19:30:00.000Z',
    place: { label: 'Lakeside Cabin', latitude: 43.9, longitude: 11.5 },
    objective_value: 3120,
    optimal: true,
    routing: 'osrm',
    routes: [
        {
            driver_id: userId,
            seats_used: 1,
            seats_total: 3,
            total_duration_s: 3120,
            total_distance_m: 41800,
            direct_duration_s: 2700,
            polyline: '_p~iF~ps|U_ulLnnqC',
            polyline_precision: 6,
            google_maps_url:
                'https://www.google.com/maps/dir/?api=1&origin=43.770000%2C11.250000&destination=43.900000%2C11.500000&travelmode=driving&waypoints=43.800000%7C11.300000',
            stops: [
                {
                    type: 'start',
                    user_id: userId,
                    label: 'alice',
                    latitude: 43.77,
                    longitude: 11.25,
                    eta: '2026-10-20T19:30:00.000Z',
                    leg_duration_s: 0,
                    detour_delta_s: 0,
                    location_source: 'live',
                    fix_age_s: 42
                },
                {
                    type: 'pickup',
                    user_id: otherUserId,
                    label: 'Bob’s flat',
                    latitude: 43.8,
                    longitude: 11.3,
                    eta: '2026-10-20T19:41:00.000Z',
                    leg_duration_s: 660,
                    detour_delta_s: 420,
                    location_source: 'home',
                    fix_age_s: null
                },
                {
                    type: 'destination',
                    user_id: userId,
                    label: 'Lakeside Cabin',
                    latitude: 43.9,
                    longitude: 11.5,
                    eta: '2026-10-20T20:22:00.000Z',
                    leg_duration_s: 2400,
                    detour_delta_s: 0,
                    location_source: 'place',
                    fix_age_s: null,
                    passenger_ids: [otherUserId]
                }
            ]
        }
    ],
    warnings: []
};

const checkpoint = {
    id: '6a0c7f7e-3d8b-4a54-9d0e-55f6f1f0c2b1',
    name: 'Office',
    emoji: '🏢',
    latitude: 45.0703,
    longitude: 7.6869,
    radius_m: 80,
    created_by: userId,
    created_at: iso,
    updated_at: iso,
    can_edit: true
};

const tokenSummary = {
    id: '0e7a3c3e-2f7b-4f63-9c55-0bb0a4f3c1d2',
    name: 'Home Assistant',
    scope: 'read',
    token_hint: 'legacy-tracker-01a1…1289',
    allowed_ips: [],
    created_at: iso,
    last_used_at: null,
    rotated_at: null
};

const auditedToken = { ...tokenSummary, user_id: userId, user_name: 'alice' };

const errorSchema = {
    type: 'object',
    required: ['error'],
    properties: {
        error: { type: 'string', description: 'A short, human-readable reason.' }
    }
};

const errorResponse = (description: string) => ({
    description,
    content: {
        'application/json': {
            schema: { $ref: '#/components/schemas/Error' },
            example: { error: description }
        }
    }
});

/** Status codes every endpoint may answer with. */
const commonErrors = {
    '400': { $ref: '#/components/responses/BadRequest' },
    '401': { $ref: '#/components/responses/Unauthorized' },
    '403': { $ref: '#/components/responses/Forbidden' },
    '500': { $ref: '#/components/responses/InternalError' }
};

/** A read or write token, or a signed-in session. */
const tokenOrSession = [{ apiToken: [] }, { bearerAuth: [] }];
/** Routes that mint credentials deliberately refuse API tokens. */
const sessionOnly = [{ bearerAuth: [] }];

export const openApiDocument = {
    openapi: '3.1.0',
    info: {
        title: 'Legacy Tracker API',
        version: '1.6.0',
        license: {
            name: 'MIT',
            url: 'https://github.com/Legacy-xForce/legacytracker/blob/main/LICENSE.md'
        },
        description: [
            'Everything the phone app and the web map do goes through this REST and WebSocket API, so your own',
            'scripts and integrations can do the same: read where people are, follow the live map, look up trips,',
            'upload positions and manage checkpoints.',
            '',
            '## Authentication',
            '',
            'Integrations authenticate with a personal API token. Create one under **Profile → API tokens** in the',
            'phone app, or **account menu → API tokens** on the web map, and send it in the `X-API-Token` header:',
            '',
            '```http',
            'X-API-Token: legacy-tracker-01a15968-64aa-707d-8904-a6a408611289',
            '```',
            '',
            'A token acts as you: it sees exactly what you see and can do what you can do, within its scope. Unlike a',
            'sign-in session it never expires and is not refreshed, so treat it like a password. It is shown once,',
            'when you create or rotate it; afterwards only a short hint such as `legacy-tracker-01a1…1289` identifies it.',
            '',
            '- **read**: every `GET` request, plus opening the live stream. Anything that changes data answers `403`.',
            '- **write**: everything your account can do, such as uploading positions, editing checkpoints or deleting',
            '  your history.',
            '',
            'A token can also be limited to the addresses that may use it. List them (or CIDR prefixes such as',
            '`198.51.100.0/24`) in the token’s **Edit** panel and anything else is refused with `403`. An empty list,',
            'which is what every token starts with, allows any address.',
            '',
            'Endpoints marked **Session only** take a signed-in session (`Authorization: Bearer <access token>` that',
            'Legacy Auth issued to a Legacy Tracker app) and refuse API tokens, so a leaked token cannot create new',
            'tokens or register devices. If both headers are present, `X-API-Token` wins.',
            '',
            '## Errors',
            '',
            'Errors carry a JSON body such as `{ "error": "This API token is read-only" }`.',
            '',
            '| Status | Meaning |',
            '| --- | --- |',
            '| 400 | The request is malformed; `error` says what is wrong. |',
            '| 401 | Missing, invalid, rotated or deleted credentials. |',
            '| 403 | The credential is valid but may not do this: a read-only token, a token used from an address it does not allow, a session-only endpoint, a person who hides from you (`not_sharing`), or an account without tracker access. |',
            '| 404 | Nothing with that id, or it is not yours. |',
            '| 409 | Conflicts, such as a checkpoint name that is taken. |',
            '| 500 | Something broke on our side. Retry later. |',
            '| 503 | A dependency the endpoint needs is unavailable, such as the Mapbox token service. Retry later. |',
            '',
            'Requests and responses are JSON. Times are ISO 8601 in UTC, distances in metres and speeds in metres per second.'
        ].join('\n')
    },
    servers: [{ url: 'https://tracker.legacy-group.tech', description: 'Production' }],
    tags: [
        {
            name: 'Profile',
            description: 'The account behind the credential.'
        },
        {
            name: 'People and live positions',
            description:
                'The live map is a WebSocket. Ask for a single-use ticket, then open the stream with it within 60 seconds: browsers cannot set headers on a WebSocket, so the ticket carries your identity. While at least one stream says its map is open, everyone’s phone reports in realtime.'
        },
        {
            name: 'Uploading locations',
            description: 'What the phone app sends while it is moving or live.'
        },
        {
            name: 'Trips and history',
            description: 'Stored positions grouped into trips, and the leaderboard built from them.'
        },
        {
            name: 'Checkpoints',
            description:
                'Shared named places (“Home”, “Office”) shown instead of a street name. Everyone can list and create them; only the creator or an admin can change or delete one (`can_edit`).'
        },
        {
            name: 'Location sharing',
            description: 'Your location is shared with everyone by default. You can hide it from specific people.'
        },
        {
            name: 'Group rides',
            description:
                'Plans who drives whom for a group going to a place, or coming back from it: which cars to use, who each car picks up and drops off and in which order, with arrival times, the extra minutes each rider adds, a map polyline and a Google Maps link per car. Nothing is stored, so it is safe to call on every tweak.'
        },
        {
            name: 'Map rendering',
            description:
                'Short-lived Mapbox credentials for the phone app. Release builds contain no Mapbox token; the app asks for one before it creates the map. Web clients use their own public token and do not call this.'
        },
        {
            name: 'Devices and app updates',
            description:
                'These serve the phone app. Registering a device mints a long-lived upload credential, so it needs a signed-in session.'
        },
        {
            name: 'Managing API tokens',
            description:
                'Create and manage tokens from your profile in the phone app or the account menu on the web, or call these with a signed-in session. API tokens cannot manage tokens, so a leaked token cannot mint replacements. A token’s allowed addresses are edited from the web map or the phone app.'
        }
    ],
    paths: {
        '/api/v1/profile': {
            get: {
                tags: ['Profile'],
                operationId: 'get-profile',
                summary: 'The caller’s profile',
                security: tokenOrSession,
                responses: {
                    '200': {
                        description: 'The profile behind the session or token.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/Profile' },
                                example: {
                                    id: userId,
                                    name: 'alice',
                                    profile_picture_url: profilePictureUrl,
                                    role: 'user',
                                    home_checkpoint_id: '6a0c7f7e-3d8b-4a54-9d0e-55f6f1f0c2b1'
                                }
                            }
                        }
                    },
                    ...commonErrors
                }
            }
        },
        '/api/v1/profile/home': {
            put: {
                tags: ['Profile'],
                operationId: 'put-profile-home',
                summary: 'Pick your home checkpoint',
                description:
                    'Chooses one of the shared checkpoints as your home, or clears it with `null`. Everyone can see the pick, including people you hide your location from: checkpoints are public, and the group ride planner needs it to plan a ride home. Deleting the checkpoint clears the pick. Only your own profile changes.',
                security: tokenOrSession,
                requestBody: {
                    required: true,
                    content: {
                        'application/json': {
                            schema: {
                                type: 'object',
                                required: ['checkpoint_id'],
                                properties: {
                                    checkpoint_id: {
                                        type: ['string', 'null'],
                                        format: 'uuid',
                                        description: 'A checkpoint id, or `null` to clear.'
                                    }
                                }
                            },
                            example: { checkpoint_id: '6a0c7f7e-3d8b-4a54-9d0e-55f6f1f0c2b1' }
                        }
                    }
                },
                responses: {
                    '200': {
                        description: 'The updated profile.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/Profile' },
                                example: {
                                    id: userId,
                                    name: 'alice',
                                    role: 'user',
                                    home_checkpoint_id: '6a0c7f7e-3d8b-4a54-9d0e-55f6f1f0c2b1'
                                }
                            }
                        }
                    },
                    '404': { description: 'No checkpoint has that id.' },
                    ...commonErrors
                }
            }
        },
        '/api/v1/rides/saved': {
            get: {
                tags: ['Group rides'],
                operationId: 'list-saved-rides',
                summary: 'List the signed-in account’s saved trips',
                security: sessionOnly,
                responses: {
                    '200': {
                        description: 'Trip IDs and names, newest first.',
                        content: { 'application/json': { example: { trips: [savedRideExample] } } }
                    },
                    ...commonErrors
                }
            },
            post: {
                tags: ['Group rides'],
                operationId: 'create-saved-ride',
                summary: 'Save a named trip',
                security: sessionOnly,
                requestBody: savedRideBody,
                responses: {
                    '201': {
                        description: 'The saved trip ID and name.',
                        content: { 'application/json': { example: savedRideExample } }
                    },
                    ...commonErrors
                }
            }
        },
        '/api/v1/rides/saved/{id}': {
            parameters: [{ name: 'id', in: 'path', required: true, schema: { type: 'string', format: 'uuid' } }],
            get: {
                tags: ['Group rides'],
                operationId: 'get-saved-ride',
                summary: 'Open a saved trip',
                security: sessionOnly,
                responses: {
                    '200': {
                        description: 'The trip name and planner setup.',
                        content: {
                            'application/json': { example: { ...savedRideExample, setup: savedRideSetupExample } }
                        }
                    },
                    '404': { description: 'The signed-in account has no saved trip with that ID.' },
                    ...commonErrors
                }
            },
            put: {
                tags: ['Group rides'],
                operationId: 'update-saved-ride',
                summary: 'Update a saved trip',
                security: sessionOnly,
                requestBody: savedRideBody,
                responses: {
                    '200': {
                        description: 'The saved trip ID and updated name.',
                        content: { 'application/json': { example: savedRideExample } }
                    },
                    '404': { description: 'The signed-in account has no saved trip with that ID.' },
                    ...commonErrors
                }
            }
        },
        '/api/v1/rides/optimize': {
            post: {
                tags: ['Group rides'],
                operationId: 'optimize-ride',
                summary: 'Plan a group ride',
                description: [
                    'Stateless: it stores nothing, so read-only tokens may call it.',
                    '',
                    '**Directions.** `to_place`: everyone starts where they are (their live position by default) and goes to `trip.place`. `from_place`: everyone starts at `trip.place` and each person is dropped at their own home by default. Per person, `origin` and `destination` override those defaults.',
                    '',
                    '**Locations.** `live` is the person’s newest position, only for people who share it with you (otherwise `403 not_sharing`). A position older than 15 minutes is used with a `stale_gps_location` warning; with no position, or one older than six hours, the person’s home is used instead when they have one. `home` is the checkpoint they picked as home, which is public. `place` is the trip’s place. `checkpoint` is any shared checkpoint. `custom` is a pin you supply.',
                    '',
                    '**Cars.** Every driver may be left out of the plan and ride as a passenger when one car will do, unless `driver_required` is true. It defaults to `false` going to a place, and to `true` coming back, where every car is parked at the start. A passenger can be locked to a driver with `preferred_driver_id`.',
                    '',
                    '**Times.** Driving times come from the road network without live traffic, plus 60 seconds at every stop that is not the end of a route. When the road network is unavailable the numbers are straight-line estimates and `routing` is `estimate`.',
                    '',
                    '**Waiting for phones.** With `refresh_stale`, phones whose position is stale are asked for a fresh one first; the call can then take up to 25 seconds.'
                ].join('\n'),
                security: tokenOrSession,
                requestBody: {
                    required: true,
                    content: {
                        'application/json': {
                            schema: { $ref: '#/components/schemas/RideOptimizeRequest' },
                            example: rideRequestExample
                        }
                    }
                },
                responses: {
                    '200': {
                        description: 'One route per car that is on the road.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/RideOptimizeResponse' },
                                example: rideResponseExample
                            }
                        }
                    },
                    '403': {
                        description:
                            'A person you asked for the live position of hides it from you: `{ "error": "not_sharing", "user_ids": [...] }`. Also the usual refusals for the credential.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/Error' },
                                example: { error: 'not_sharing', user_ids: [otherUserId] }
                            }
                        }
                    },
                    '404': {
                        description:
                            'A participant does not exist (`{ "error": "Unknown user", "user_ids": [...] }`) or the place’s checkpoint does not.'
                    },
                    '422': {
                        description:
                            'No plan exists. Either `{ "error": "unresolvable_location", "problems": [{ "user_id", "field": "origin" | "destination", "reason": "no_home_set" | "no_live_location" | "unknown_checkpoint" }] }`, or `{ "error": "no_feasible_plan", "warnings": [{ "code": "insufficient_seats" | "pin_infeasible", "message" }] }`.'
                    },
                    '400': { $ref: '#/components/responses/BadRequest' },
                    '401': { $ref: '#/components/responses/Unauthorized' },
                    '500': { $ref: '#/components/responses/InternalError' }
                }
            }
        },
        '/api/v1/streams/ticket': {
            post: {
                tags: ['People and live positions'],
                operationId: 'stream-ticket',
                summary: 'Get a WebSocket ticket',
                description:
                    'Allowed for read tokens: it changes nothing. A stream opened with a read token ignores location uploads.',
                security: tokenOrSession,
                responses: {
                    '200': {
                        description: 'A single-use ticket, valid for 60 seconds.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/StreamTicket' },
                                example: { ticket: '3f1d2a57-7c7e-4f8e-8f43-0a1d6f9b2c11' }
                            }
                        }
                    },
                    ...commonErrors
                }
            }
        },
        '/api/v1/stream': {
            get: {
                tags: ['People and live positions'],
                operationId: 'stream',
                summary: 'Open the live stream (WebSocket)',
                description: [
                    'Upgrade to a WebSocket at `wss://<host>/api/v1/stream?ticket=…`. The server first sends a',
                    '`snapshot` of everyone you can see, then one message per position or presence change. Send',
                    '`{"type":"map_active","active":true}` while your map is on screen (and `false` when it is not) to',
                    'put phones into realtime mode. People who hide their location from you appear with `sharing: false`',
                    'and no coordinates. When the session that opened the stream signs out, the server sends',
                    '`{"type":"signed_out"}` and closes it.',
                    '',
                    '```js',
                    'const res = await fetch(`${BASE}/api/v1/streams/ticket`, {',
                    "  method: 'POST',",
                    "  headers: { 'X-API-Token': TOKEN }",
                    '});',
                    'const { ticket } = await res.json();',
                    "const ws = new WebSocket(`${BASE.replace(/^http/, 'ws')}/api/v1/stream?ticket=${ticket}`);",
                    "ws.onopen = () => ws.send(JSON.stringify({ type: 'map_active', active: true }));",
                    'ws.onmessage = (event) => console.log(JSON.parse(event.data));',
                    '```'
                ].join('\n'),
                security: tokenOrSession,
                parameters: [
                    {
                        name: 'ticket',
                        in: 'query',
                        required: true,
                        description: 'From `POST /api/v1/streams/ticket`; single use.',
                        schema: { type: 'string', format: 'uuid' }
                    }
                ],
                responses: {
                    '101': {
                        description:
                            'Switching protocols to WebSocket. The first message is a `snapshot`; later messages are position or presence changes.'
                    },
                    ...commonErrors
                }
            }
        },
        '/api/v1/users/{userId}/location-refresh': {
            post: {
                tags: ['People and live positions'],
                operationId: 'location-refresh',
                summary: 'Wake someone’s phone for a fresh position',
                description:
                    'Waits up to 25 seconds for the phone to report a fix newer than the position already held, then returns their current entry.',
                security: tokenOrSession,
                parameters: [
                    {
                        name: 'userId',
                        in: 'path',
                        required: true,
                        description: 'The person to locate.',
                        schema: { type: 'string' }
                    }
                ],
                responses: {
                    '200': {
                        description: 'The refreshed entry.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/RosterEntry' },
                                example: rosterEntry
                            }
                        }
                    },
                    ...commonErrors,
                    '403': errorResponse('`not_sharing`: they hide their location from you.'),
                    '404': errorResponse('Unknown user.'),
                    '409': errorResponse('`no_device`: they have no phone registered.'),
                    '504': errorResponse('`device_unreachable`: the phone did not report a fresh fix in time.')
                }
            }
        },
        '/api/v1/location': {
            post: {
                tags: ['Uploading locations'],
                operationId: 'post-location',
                summary: 'Upload one or more positions',
                description: [
                    'Send one point or an array, in any order. Points are stored idempotently on their timestamp, so',
                    're-sending a batch is safe. `source: "live"` points are broadcast to viewers but never stored.',
                    '`live_ttl_s` above zero means someone is watching and the uploader should report in realtime for that long.',
                    'Native engines authenticate with `Authorization: Device <token>`; an opted-in upload whose token',
                    'is due for rotation also receives a `device_token` to use for subsequent uploads.'
                ].join(' '),
                security: tokenOrSession,
                parameters: [
                    {
                        name: 'X-Token-Rotation',
                        in: 'header',
                        description:
                            'Set to `1` to opt into device-token rotation. Clients that omit it keep their token unchanged.',
                        schema: { type: 'string', enum: ['1'] }
                    }
                ],
                requestBody: {
                    required: true,
                    content: {
                        'application/json': {
                            schema: {
                                oneOf: [
                                    { $ref: '#/components/schemas/LocationSample' },
                                    { type: 'array', items: { $ref: '#/components/schemas/LocationSample' } }
                                ]
                            },
                            examples: {
                                single: {
                                    summary: 'One point',
                                    value: [
                                        {
                                            coords: {
                                                latitude: 45.0703,
                                                longitude: 7.6869,
                                                speed: 12.5,
                                                heading: 270,
                                                accuracy: 4.8
                                            },
                                            timestamp: iso,
                                            source: 'move',
                                            battery_level: 81,
                                            is_charging: false,
                                            app_version: '1.9.2'
                                        }
                                    ]
                                },
                                batch: {
                                    summary: 'A batch of points',
                                    value: [
                                        {
                                            coords: {
                                                latitude: 45.0703,
                                                longitude: 7.6869,
                                                speed: 12.5,
                                                heading: 270,
                                                accuracy: 4.8
                                            },
                                            timestamp: '2026-10-20T08:15:00.000Z',
                                            source: 'move'
                                        },
                                        {
                                            coords: {
                                                latitude: 45.0711,
                                                longitude: 7.6882,
                                                speed: 0,
                                                heading: null,
                                                accuracy: 6
                                            },
                                            timestamp: '2026-10-20T08:15:30.000Z',
                                            source: 'trip_end'
                                        }
                                    ]
                                }
                            }
                        }
                    }
                },
                responses: {
                    '200': {
                        description: 'How many points were accepted and stored.',
                        headers: {
                            'Cache-Control': {
                                description: '`no-store` when the response contains a rotated `device_token`.',
                                schema: { type: 'string' }
                            }
                        },
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/LocationUploadResult' },
                                example: { received: 1, stored: 1, live_ttl_s: 0 }
                            }
                        }
                    },
                    ...commonErrors
                }
            }
        },
        '/api/v1/history': {
            get: {
                tags: ['Trips and history'],
                operationId: 'get-history',
                summary: 'Someone’s trips and stops in a time window',
                description:
                    'Stored points grouped into trips, with the stays between them as stops (at least 10 minutes at the same spot, from arrival to the next departure). Windows are capped at 30 days, or 93 days with `points=false`.',
                security: tokenOrSession,
                parameters: [
                    {
                        name: 'user_id',
                        in: 'query',
                        description: 'Whose trips. Defaults to you.',
                        schema: { type: 'string', format: 'uuid' }
                    },
                    {
                        name: 'from',
                        in: 'query',
                        description: 'Defaults to 7 days before `to`.',
                        schema: { type: 'string', format: 'date-time' }
                    },
                    {
                        name: 'to',
                        in: 'query',
                        description: 'Defaults to now.',
                        schema: { type: 'string', format: 'date-time' }
                    },
                    {
                        name: 'points',
                        in: 'query',
                        description: '`false` leaves the points out (summaries only).',
                        schema: { type: 'boolean', default: true }
                    }
                ],
                responses: {
                    '200': {
                        description: 'The trips in the window.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/HistoryResponse' },
                                example: {
                                    user_id: userId,
                                    profile_picture_url: profilePictureUrl,
                                    from: '2026-10-13T08:15:00.000Z',
                                    to: iso,
                                    truncated: false,
                                    sessions: [
                                        {
                                            start_at: '2026-10-19T17:02:10.000Z',
                                            end_at: '2026-10-19T17:31:44.000Z',
                                            duration_seconds: 1774,
                                            distance_meters: 12400,
                                            avg_speed: 7.0,
                                            top_speed: 24.1,
                                            point_count: 2,
                                            points: [
                                                {
                                                    latitude: 45.0703,
                                                    longitude: 7.6869,
                                                    speed: 0,
                                                    heading: null,
                                                    accuracy: 5,
                                                    recorded_at: '2026-10-19T17:02:10.000Z'
                                                }
                                            ]
                                        }
                                    ],
                                    stops: [
                                        {
                                            start_at: '2026-10-19T17:31:44.000Z',
                                            end_at: '2026-10-19T18:02:10.000Z',
                                            duration_seconds: 1826,
                                            latitude: 45.0703,
                                            longitude: 7.6869,
                                            point_count: 2
                                        }
                                    ]
                                }
                            }
                        }
                    },
                    ...commonErrors,
                    '403': errorResponse('`not_sharing`: they hide their location from you.')
                }
            },
            delete: {
                tags: ['Trips and history'],
                operationId: 'delete-history',
                summary: 'Erase your own stored points',
                description:
                    'Deletes your points between `from` and `to`, both inclusive. There is no `user_id`: nobody can erase someone else’s history. Windows are capped at 30 days.',
                security: tokenOrSession,
                parameters: [
                    {
                        name: 'from',
                        in: 'query',
                        required: true,
                        description: 'Start of the window.',
                        schema: { type: 'string', format: 'date-time' }
                    },
                    {
                        name: 'to',
                        in: 'query',
                        required: true,
                        description: 'End of the window.',
                        schema: { type: 'string', format: 'date-time' }
                    }
                ],
                responses: {
                    '200': {
                        description: 'How many points were deleted.',
                        content: {
                            'application/json': {
                                schema: {
                                    type: 'object',
                                    required: ['deleted'],
                                    properties: { deleted: { type: 'integer' } }
                                },
                                example: { deleted: 42 }
                            }
                        }
                    },
                    ...commonErrors
                }
            }
        },
        '/api/v1/leaderboard': {
            get: {
                tags: ['Trips and history'],
                operationId: 'leaderboard',
                summary: 'Who travelled furthest',
                description:
                    'Built from the same trips as the history, furthest first. Lists everyone with a trip in the window, plus you; people who hide from you are left out. Windows are capped at 366 days.',
                security: tokenOrSession,
                parameters: [
                    {
                        name: 'from',
                        in: 'query',
                        required: true,
                        description: 'Start of the window.',
                        schema: { type: 'string', format: 'date-time' }
                    },
                    {
                        name: 'to',
                        in: 'query',
                        required: true,
                        description: 'End of the window.',
                        schema: { type: 'string', format: 'date-time' }
                    }
                ],
                responses: {
                    '200': {
                        description: 'The ranking for the window.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/LeaderboardResponse' },
                                example: {
                                    from: '2026-10-01T00:00:00.000Z',
                                    to: '2026-11-01T00:00:00.000Z',
                                    entries: [
                                        {
                                            user_id: userId,
                                            username: 'alice',
                                            profile_picture_url: profilePictureUrl,
                                            rank: 1,
                                            distance_meters: 312000,
                                            duration_seconds: 21600,
                                            avg_speed: 14.4,
                                            top_speed: 36.1,
                                            trip_count: 18
                                        }
                                    ]
                                }
                            }
                        }
                    },
                    ...commonErrors
                }
            }
        },
        '/api/v1/checkpoints': {
            get: {
                tags: ['Checkpoints'],
                operationId: 'list-checkpoints',
                summary: 'List all checkpoints',
                security: tokenOrSession,
                responses: {
                    '200': {
                        description: 'Every checkpoint, newest first.',
                        content: {
                            'application/json': {
                                schema: {
                                    type: 'object',
                                    required: ['checkpoints'],
                                    properties: {
                                        checkpoints: {
                                            type: 'array',
                                            items: { $ref: '#/components/schemas/Checkpoint' }
                                        }
                                    }
                                },
                                example: { checkpoints: [checkpoint] }
                            }
                        }
                    },
                    ...commonErrors
                }
            },
            post: {
                tags: ['Checkpoints'],
                operationId: 'create-checkpoint',
                summary: 'Create a checkpoint',
                security: tokenOrSession,
                requestBody: {
                    required: true,
                    content: {
                        'application/json': {
                            schema: { $ref: '#/components/schemas/CheckpointInput' },
                            example: { name: 'Office', latitude: 45.0703, longitude: 7.6869, radius_m: 80 }
                        }
                    }
                },
                responses: {
                    '201': {
                        description: 'The created checkpoint.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/Checkpoint' },
                                example: checkpoint
                            }
                        }
                    },
                    '409': errorResponse('A checkpoint with that name already exists.'),
                    ...commonErrors
                }
            }
        },
        '/api/v1/checkpoints/{id}': {
            patch: {
                tags: ['Checkpoints'],
                operationId: 'update-checkpoint',
                summary: 'Change a checkpoint',
                description: 'Takes the same full body as creating one.',
                security: tokenOrSession,
                parameters: [
                    {
                        name: 'id',
                        in: 'path',
                        required: true,
                        description: 'Checkpoint id.',
                        schema: { type: 'string', format: 'uuid' }
                    }
                ],
                requestBody: {
                    required: true,
                    content: {
                        'application/json': {
                            schema: { $ref: '#/components/schemas/CheckpointInput' },
                            example: { name: 'Office', latitude: 45.0703, longitude: 7.6869, radius_m: 120 }
                        }
                    }
                },
                responses: {
                    '200': {
                        description: 'The updated checkpoint.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/Checkpoint' },
                                example: { ...checkpoint, radius_m: 120 }
                            }
                        }
                    },
                    ...commonErrors,
                    '403': errorResponse('You did not create it and are not an admin.'),
                    '409': errorResponse('Name already taken.')
                }
            },
            delete: {
                tags: ['Checkpoints'],
                operationId: 'delete-checkpoint',
                summary: 'Delete a checkpoint',
                security: tokenOrSession,
                parameters: [
                    {
                        name: 'id',
                        in: 'path',
                        required: true,
                        description: 'Checkpoint id.',
                        schema: { type: 'string', format: 'uuid' }
                    }
                ],
                responses: {
                    '200': {
                        description: 'The checkpoint was deleted.',
                        content: {
                            'application/json': {
                                schema: {
                                    type: 'object',
                                    required: ['deleted'],
                                    properties: { deleted: { type: 'boolean' } }
                                },
                                example: { deleted: true }
                            }
                        }
                    },
                    ...commonErrors,
                    '403': errorResponse('You did not create it and are not an admin.')
                }
            }
        },
        '/api/v1/checkpoint-notifications': {
            get: {
                tags: ['Checkpoints'],
                operationId: 'get-checkpoint-notifications',
                summary: 'Read checkpoint arrival preferences',
                security: sessionOnly,
                responses: {
                    '200': {
                        description: 'Current preferences and the users who share with the caller.',
                        content: {
                            'application/json': { schema: { $ref: '#/components/schemas/CheckpointNotifications' } }
                        }
                    },
                    ...commonErrors
                }
            },
            patch: {
                tags: ['Checkpoints'],
                operationId: 'patch-checkpoint-notifications',
                summary: 'Change checkpoint arrival preferences',
                description:
                    'Choose one change shape. Pausing alerts preserves selections. A future-checkpoint toggle applies to one user. A bulk change applies to each combination of user and checkpoint IDs supplied.',
                security: sessionOnly,
                requestBody: {
                    required: true,
                    content: {
                        'application/json': {
                            schema: {
                                oneOf: [
                                    {
                                        type: 'object',
                                        required: ['enabled'],
                                        additionalProperties: false,
                                        properties: { enabled: { type: 'boolean' } }
                                    },
                                    {
                                        type: 'object',
                                        required: ['user_id', 'include_new_checkpoints'],
                                        additionalProperties: false,
                                        properties: {
                                            user_id: { type: 'string' },
                                            include_new_checkpoints: { type: 'boolean' }
                                        }
                                    },
                                    {
                                        type: 'object',
                                        required: ['user_ids', 'checkpoint_ids', 'selected'],
                                        additionalProperties: false,
                                        properties: {
                                            user_ids: { type: 'array', minItems: 1, items: { type: 'string' } },
                                            checkpoint_ids: {
                                                type: 'array',
                                                minItems: 1,
                                                items: { type: 'string', format: 'uuid' }
                                            },
                                            selected: { type: 'boolean' }
                                        }
                                    }
                                ]
                            }
                        }
                    }
                },
                responses: {
                    '200': {
                        description: 'Updated preferences.',
                        content: {
                            'application/json': { schema: { $ref: '#/components/schemas/CheckpointNotifications' } }
                        }
                    },
                    ...commonErrors,
                    '409': errorResponse('A selected user or checkpoint is no longer available.')
                }
            }
        },
        '/api/v1/sharing': {
            get: {
                tags: ['Location sharing'],
                operationId: 'get-sharing',
                summary: 'Who you hide from',
                security: tokenOrSession,
                responses: {
                    '200': {
                        description: 'The people your location is hidden from.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/Sharing' },
                                example: { hidden_from: [otherUserId] }
                            }
                        }
                    },
                    ...commonErrors
                }
            }
        },
        '/api/v1/sharing/{viewerId}': {
            put: {
                tags: ['Location sharing'],
                operationId: 'put-sharing',
                summary: 'Show or hide your location from someone',
                security: tokenOrSession,
                parameters: [
                    {
                        name: 'viewerId',
                        in: 'path',
                        required: true,
                        description: 'The other person.',
                        schema: { type: 'string' }
                    }
                ],
                requestBody: {
                    required: true,
                    content: {
                        'application/json': {
                            schema: {
                                type: 'object',
                                required: ['enabled'],
                                properties: {
                                    enabled: {
                                        type: 'boolean',
                                        description: '`false` hides you from them.'
                                    }
                                }
                            },
                            example: { enabled: false }
                        }
                    }
                },
                responses: {
                    '200': {
                        description: 'The updated list of people you hide from.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/Sharing' },
                                example: { hidden_from: [otherUserId] }
                            }
                        }
                    },
                    ...commonErrors
                }
            }
        },
        '/api/v1/devices': {
            post: {
                tags: ['Devices and app updates'],
                operationId: 'register-device',
                summary: 'Register a phone for background uploads',
                description:
                    'Only sessions of the Legacy Tracker phone app may register devices; a web session gets 403. One phone per account: the account’s other phones are signed out, and a phone signed out that way gets 409 instead of a new credential until the user signs in again.',
                security: sessionOnly,
                requestBody: {
                    required: true,
                    content: {
                        'application/json': {
                            schema: { $ref: '#/components/schemas/DeviceRegistration' },
                            example: { platform: 'android' }
                        }
                    }
                },
                responses: {
                    '201': {
                        description: 'The new device id and its long-lived upload token.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/DeviceCredentials' },
                                example: { device_id: '8f6f…', device_token: '…' }
                            }
                        }
                    },
                    '409': errorResponse(
                        'The phone was signed out by a sign-in on another phone and must sign in again.'
                    ),
                    ...commonErrors
                }
            }
        },
        '/api/v1/devices/{id}': {
            delete: {
                tags: ['Devices and app updates'],
                operationId: 'delete-device',
                summary: 'Revoke a phone’s upload credential',
                security: tokenOrSession,
                parameters: [
                    {
                        name: 'id',
                        in: 'path',
                        required: true,
                        description: 'Device id.',
                        schema: { type: 'string' }
                    }
                ],
                responses: {
                    '200': {
                        description: 'The device credential was revoked.',
                        content: {
                            'application/json': {
                                schema: {
                                    type: 'object',
                                    required: ['revoked'],
                                    properties: { revoked: { type: 'boolean' } }
                                },
                                example: { revoked: true }
                            }
                        }
                    },
                    ...commonErrors
                }
            }
        },
        '/api/v1/devices/{id}/status': {
            get: {
                tags: ['Devices and app updates'],
                operationId: 'device-status',
                summary: 'Whether this phone still holds the account’s credential',
                description:
                    'One phone per account: signing in on another phone revokes this one. The app asks on launch and resume, and returns to the sign-in screen when `replaced` is true.',
                security: tokenOrSession,
                parameters: [
                    {
                        name: 'id',
                        in: 'path',
                        required: true,
                        description: 'Device id.',
                        schema: { type: 'string' }
                    }
                ],
                responses: {
                    '200': {
                        description: 'The credential’s state.',
                        content: {
                            'application/json': {
                                schema: {
                                    type: 'object',
                                    required: ['active', 'replaced'],
                                    properties: {
                                        active: {
                                            type: 'boolean',
                                            description: 'The device exists and has not been revoked.'
                                        },
                                        replaced: {
                                            type: 'boolean',
                                            description: 'Another phone signed in to the same account.'
                                        }
                                    }
                                },
                                example: { active: false, replaced: true }
                            }
                        }
                    },
                    ...commonErrors
                }
            }
        },
        '/api/v1/mapbox/token': {
            post: {
                tags: ['Map rendering'],
                operationId: 'mapbox-token',
                summary: 'Get a short-lived Mapbox token',
                description:
                    'Mints a temporary Mapbox token for the signed-in phone app. `503` when the server has no Mapbox credentials or Mapbox refuses the request. Never call this from a web client; the web uses its URL-restricted public token instead.',
                security: sessionOnly,
                responses: {
                    '200': {
                        description: 'A temporary token. The response is not cacheable.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/MapboxToken' },
                                example: {
                                    token: 'tk.eyJ1IjoibGVnYWN5LXRyYWNrZXIiLCJleHAiOjE3OTI5NDAwMDB9.signature',
                                    expires_at: '2026-10-25T13:00:00.000Z'
                                }
                            }
                        }
                    },
                    '503': errorResponse('Map rendering is not configured or temporarily unavailable.'),
                    ...commonErrors
                }
            }
        },
        '/api/v1/fcm-token': {
            post: {
                tags: ['Devices and app updates'],
                operationId: 'fcm-token',
                summary: 'Register a phone’s push token',
                security: sessionOnly,
                requestBody: {
                    required: true,
                    content: {
                        'application/json': {
                            schema: {
                                type: 'object',
                                required: ['token'],
                                properties: {
                                    token: {
                                        type: 'string',
                                        description: 'Firebase Cloud Messaging token.'
                                    }
                                }
                            },
                            example: { token: '…' }
                        }
                    }
                },
                responses: {
                    '200': {
                        description: 'The token was stored.',
                        content: {
                            'application/json': {
                                schema: {
                                    type: 'object',
                                    required: ['ok'],
                                    properties: { ok: { type: 'boolean' } }
                                },
                                example: { ok: true }
                            }
                        }
                    },
                    ...commonErrors
                }
            }
        },
        '/health': {
            get: {
                tags: ['Devices and app updates'],
                operationId: 'health',
                summary: 'Liveness probe',
                description: 'The container healthcheck. Always `200 {"status":"ok"}` while the process is up.',
                security: [],
                responses: {
                    '200': {
                        description: 'The server is up.',
                        content: {
                            'application/json': {
                                schema: {
                                    type: 'object',
                                    required: ['status'],
                                    properties: { status: { type: 'string', enum: ['ok'] } }
                                }
                            }
                        }
                    }
                }
            }
        },
        '/api/v1/app/android/latest': {
            get: {
                tags: ['Devices and app updates'],
                operationId: 'android-latest',
                summary: 'The current Android release',
                description: '204 when none is published.',
                security: [],
                responses: {
                    '200': {
                        description: 'The latest published Android release.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/AndroidRelease' },
                                example: {
                                    version_code: 11,
                                    version_name: '1.5.0',
                                    apk_url:
                                        'https://github.com/Legacy-xForce/legacytracker/releases/download/android-v1.5.0+11/app-release.apk',
                                    sha256: '…',
                                    size: 41234567,
                                    notes: '…',
                                    published_at: iso,
                                    min_supported_code: 0
                                }
                            }
                        }
                    },
                    '204': { description: 'No Android release is published yet.' },
                    ...commonErrors
                }
            }
        },
        '/api/v1/app/android/nightly': {
            get: {
                tags: ['Devices and app updates'],
                operationId: 'android-nightly',
                summary: 'The newest nightly CI build',
                description:
                    'Opt-in channel: the raw --release APK from the rolling nightly prerelease. 204 when no complete build is published. Never pushed; only devices whose owner selected the nightly channel call it.',
                security: [],
                responses: {
                    '200': {
                        description: 'The newest nightly build.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/AndroidRelease' },
                                example: {
                                    version_code: 29,
                                    version_name: '1.8.0+nightly.0ef1325',
                                    apk_url:
                                        'https://github.com/Legacy-xForce/legacytracker/releases/download/nightly/legacytracker-0ef1325.apk',
                                    sha256: '…',
                                    size: 129000000,
                                    notes: 'Nightly build from commit 0ef1325.',
                                    published_at: iso,
                                    min_supported_code: 0,
                                    channel: 'nightly',
                                    commit: '0ef1325'
                                }
                            }
                        }
                    },
                    '204': { description: 'No nightly build is published yet.' },
                    ...commonErrors
                }
            }
        },
        '/api/v1/api-tokens': {
            get: {
                tags: ['Managing API tokens'],
                operationId: 'list-tokens',
                summary: 'List your tokens',
                description: 'Never includes the secret, only a short hint.',
                security: sessionOnly,
                responses: {
                    '200': {
                        description: 'Your tokens, newest first.',
                        content: {
                            'application/json': {
                                schema: {
                                    type: 'object',
                                    required: ['tokens'],
                                    properties: {
                                        tokens: {
                                            type: 'array',
                                            items: { $ref: '#/components/schemas/ApiTokenSummary' }
                                        },
                                        your_ip: {
                                            type: 'string',
                                            description:
                                                'The address this request arrived from, so a restriction can be written down instead of guessed.'
                                        }
                                    }
                                },
                                example: { tokens: [tokenSummary], your_ip: '203.0.113.7' }
                            }
                        }
                    },
                    ...commonErrors
                }
            },
            post: {
                tags: ['Managing API tokens'],
                operationId: 'create-token',
                summary: 'Create a token',
                description: 'The full token is in this response only. Up to 25 tokens per account.',
                security: sessionOnly,
                requestBody: {
                    required: true,
                    content: {
                        'application/json': {
                            schema: { $ref: '#/components/schemas/CreateApiToken' },
                            example: { name: 'Home Assistant', scope: 'read' }
                        }
                    }
                },
                responses: {
                    '201': {
                        description: 'The created token. `token` is shown only once.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/CreatedApiToken' },
                                example: {
                                    ...tokenSummary,
                                    token: 'legacy-tracker-01a15968-64aa-707d-8904-a6a408611289'
                                }
                            }
                        }
                    },
                    ...commonErrors
                }
            }
        },
        '/api/v1/api-tokens/all': {
            get: {
                tags: ['Managing API tokens'],
                operationId: 'list-all-tokens',
                summary: 'List everyone’s tokens',
                description:
                    'For security, any signed-in user can see every live token on the tracker: owner, scope, hint and usage. Secrets are never included. Deleted tokens are not listed and remain inspectable only in the database.',
                security: sessionOnly,
                responses: {
                    '200': {
                        description: 'Every token, ordered by owner then newest first.',
                        content: {
                            'application/json': {
                                schema: {
                                    type: 'object',
                                    required: ['tokens'],
                                    properties: {
                                        tokens: {
                                            type: 'array',
                                            items: { $ref: '#/components/schemas/AuditedApiToken' }
                                        }
                                    }
                                },
                                example: { tokens: [auditedToken] }
                            }
                        }
                    },
                    ...commonErrors
                }
            }
        },
        '/api/v1/api-tokens/{id}/rotate': {
            post: {
                tags: ['Managing API tokens'],
                operationId: 'rotate-token',
                summary: 'Rotate a token',
                description: 'Issues a new value; the old one stops working at once.',
                security: sessionOnly,
                parameters: [
                    {
                        name: 'id',
                        in: 'path',
                        required: true,
                        description: 'Token id.',
                        schema: { type: 'string', format: 'uuid' }
                    }
                ],
                responses: {
                    '200': {
                        description: 'The rotated token. `token` is shown only once.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/CreatedApiToken' },
                                example: {
                                    ...tokenSummary,
                                    rotated_at: iso,
                                    token: 'legacy-tracker-5b0e2d1c-…'
                                }
                            }
                        }
                    },
                    ...commonErrors
                }
            }
        },
        '/api/v1/api-tokens/{id}/requests': {
            get: {
                tags: ['Managing API tokens'],
                operationId: 'list-token-requests',
                summary: 'List requests made with a token',
                description:
                    'Newest first, one page at a time. Any signed-in user may read any live token’s trail; this is the audit log that keeps integrations accountable. Includes requests the token’s scope or allowed addresses refused. Query strings are never stored. Pass `next_before` back as `before` to read older entries.',
                security: sessionOnly,
                parameters: [
                    {
                        name: 'id',
                        in: 'path',
                        required: true,
                        description: 'Token id.',
                        schema: { type: 'string', format: 'uuid' }
                    },
                    {
                        name: 'limit',
                        in: 'query',
                        required: false,
                        description: 'How many entries to return (1–200, default 50).',
                        schema: { type: 'integer', minimum: 1, maximum: 200, default: 50 }
                    },
                    {
                        name: 'before',
                        in: 'query',
                        required: false,
                        description: 'Return entries older than this request id, from `next_before`.',
                        schema: { type: 'string', pattern: '^\\d+$' }
                    }
                ],
                responses: {
                    '200': {
                        description: 'One page of the token’s requests.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/ApiTokenRequestPage' },
                                example: {
                                    requests: [
                                        {
                                            id: '42',
                                            method: 'GET',
                                            path: '/api/v1/history',
                                            status_code: 200,
                                            client_ip: '203.0.113.7',
                                            user_agent: 'Home Assistant/2026.10',
                                            duration_ms: 12,
                                            created_at: iso
                                        }
                                    ],
                                    has_more: false,
                                    next_before: null
                                }
                            }
                        }
                    },
                    '404': errorResponse('No live token has that id.'),
                    ...commonErrors
                }
            }
        },
        '/api/v1/api-tokens/{id}': {
            patch: {
                tags: ['Managing API tokens'],
                operationId: 'update-token',
                summary: 'Change the addresses a token may be used from',
                description:
                    'Replaces the allowlist, which applies to the very next request. An empty list means no restriction, and that is what every token starts with. Requests from outside the list get `403 { "error": "This API token is not allowed from your address" }`, and the server log names the address it saw.',
                security: sessionOnly,
                parameters: [
                    {
                        name: 'id',
                        in: 'path',
                        required: true,
                        description: 'Token id.',
                        schema: { type: 'string', format: 'uuid' }
                    }
                ],
                requestBody: {
                    required: true,
                    content: {
                        'application/json': {
                            schema: { $ref: '#/components/schemas/UpdateApiToken' },
                            example: { allowed_ips: ['203.0.113.7', '198.51.100.0/24'] }
                        }
                    }
                },
                responses: {
                    '200': {
                        description: 'The token with the list as stored now.',
                        content: {
                            'application/json': {
                                schema: { $ref: '#/components/schemas/ApiTokenSummary' },
                                example: { ...tokenSummary, allowed_ips: ['203.0.113.7', '198.51.100.0/24'] }
                            }
                        }
                    },
                    ...commonErrors
                }
            },
            delete: {
                tags: ['Managing API tokens'],
                operationId: 'delete-token',
                summary: 'Delete a token',
                security: sessionOnly,
                parameters: [
                    {
                        name: 'id',
                        in: 'path',
                        required: true,
                        description: 'Token id.',
                        schema: { type: 'string', format: 'uuid' }
                    }
                ],
                responses: {
                    '200': {
                        description: 'The token was deleted.',
                        content: {
                            'application/json': {
                                schema: {
                                    type: 'object',
                                    required: ['deleted'],
                                    properties: { deleted: { type: 'boolean' } }
                                },
                                example: { deleted: true }
                            }
                        }
                    },
                    ...commonErrors
                }
            }
        }
    },
    components: {
        securitySchemes: {
            apiToken: {
                type: 'apiKey',
                in: 'header',
                name: 'X-API-Token',
                description:
                    'Personal API token (`legacy-tracker-…`) created from Profile → API tokens. A `read` token may only perform `GET` requests and open the live stream; a `write` token may do anything the session can.'
            },
            bearerAuth: {
                type: 'http',
                scheme: 'bearer',
                bearerFormat: 'JWT',
                description:
                    'Access token issued by Legacy Auth to the Legacy Tracker app. Needed for the session-only endpoints that mint credentials.'
            }
        },
        schemas: {
            LocationSpec: {
                description:
                    'Where a person starts or ends. `live` and `home` are resolved on the server; coordinates sent for them are never trusted.',
                oneOf: [
                    {
                        type: 'object',
                        required: ['source'],
                        properties: { source: { type: 'string', enum: ['live', 'home', 'place'] } }
                    },
                    {
                        type: 'object',
                        required: ['source', 'checkpoint_id'],
                        properties: {
                            source: { type: 'string', const: 'checkpoint' },
                            checkpoint_id: { type: 'string', format: 'uuid' }
                        }
                    },
                    {
                        type: 'object',
                        required: ['source', 'latitude', 'longitude'],
                        properties: {
                            source: { type: 'string', const: 'custom' },
                            latitude: { type: 'number', minimum: -90, maximum: 90 },
                            longitude: { type: 'number', minimum: -180, maximum: 180 },
                            label: { type: 'string', maxLength: 80 }
                        }
                    }
                ]
            },
            RideOptimizeRequest: {
                type: 'object',
                required: ['trip', 'mode', 'participants'],
                properties: {
                    trip: {
                        type: 'object',
                        required: ['direction', 'place'],
                        properties: {
                            direction: { type: 'string', enum: ['to_place', 'from_place'] },
                            place: {
                                type: 'object',
                                description: 'A checkpoint, or coordinates.',
                                properties: {
                                    checkpoint_id: { type: 'string', format: 'uuid' },
                                    latitude: { type: 'number' },
                                    longitude: { type: 'number' },
                                    label: { type: 'string', maxLength: 80 }
                                }
                            },
                            depart_at: {
                                type: 'string',
                                format: 'date-time',
                                description: 'Defaults to now; a time in the past means now. At most 14 days ahead.'
                            }
                        }
                    },
                    mode: {
                        type: 'string',
                        enum: ['fastest_total', 'balanced_detours'],
                        description:
                            '`fastest_total` minimises the combined driving time of all cars. `balanced_detours` minimises `alpha` × the combined time + (1 − `alpha`) × the longest single trip, so no driver gets an unfair detour.'
                    },
                    alpha: {
                        type: 'number',
                        minimum: 0,
                        maximum: 1,
                        default: 0.6,
                        description: 'Only for `balanced_detours`.'
                    },
                    avoid_highways: {
                        type: 'boolean',
                        default: false,
                        description: 'Avoid motorways in routing and navigation links.'
                    },
                    refresh_stale: {
                        type: 'boolean',
                        default: false,
                        description: 'Ask phones with a stale position for a fresh one first (up to 25 s).'
                    },
                    participants: {
                        type: 'array',
                        minItems: 1,
                        maxItems: 25,
                        description: 'At most 25 people and 6 drivers, at least one driver, each user once.',
                        items: {
                            type: 'object',
                            required: ['user_id', 'role'],
                            properties: {
                                manual_name: {
                                    type: 'string',
                                    maxLength: 80,
                                    description:
                                        'Name of a plan-local Calendar participant. Requires a calendar-prefixed user id and a custom location or checkpoint on the home side.'
                                },
                                user_id: { type: 'string' },
                                role: { type: 'string', enum: ['driver', 'passenger'] },
                                passenger_seats: {
                                    type: 'integer',
                                    minimum: 0,
                                    maximum: 8,
                                    description: 'Drivers only, required: seats besides the driver’s own.'
                                },
                                driver_required: {
                                    type: 'boolean',
                                    description:
                                        'Drivers only. `true` keeps them behind the wheel. Defaults to `false` for `to_place` and `true` for `from_place`.'
                                },
                                preferred_driver_id: {
                                    type: ['string', 'null'],
                                    description: 'Passengers only: lock them to this driver (who then always drives).'
                                },
                                origin: { $ref: '#/components/schemas/LocationSpec' },
                                destination: { $ref: '#/components/schemas/LocationSpec' }
                            }
                        }
                    }
                }
            },
            RideStop: {
                type: 'object',
                required: [
                    'type',
                    'user_id',
                    'label',
                    'latitude',
                    'longitude',
                    'eta',
                    'leg_duration_s',
                    'detour_delta_s',
                    'location_source',
                    'fix_age_s'
                ],
                properties: {
                    type: {
                        type: 'string',
                        enum: ['start', 'pickup', 'dropoff', 'destination'],
                        description:
                            'Riders who get out where the driver’s route ends are listed in `passenger_ids` of the `destination` stop instead of as `dropoff` stops.'
                    },
                    user_id: { type: 'string' },
                    label: { type: 'string' },
                    latitude: { type: 'number' },
                    longitude: { type: 'number' },
                    eta: { type: 'string', format: 'date-time', description: 'When the car arrives.' },
                    leg_duration_s: {
                        type: 'integer',
                        description: 'Driving time from the previous stop; 0 at the same place.'
                    },
                    detour_delta_s: {
                        type: 'integer',
                        description:
                            'A rider’s stops: seconds the car’s trip grows because of them. The pickup and the dropoff carry the same value, so do not add them up. 0 on `start` and `destination`.'
                    },
                    location_source: {
                        type: 'string',
                        enum: ['live', 'home', 'custom', 'checkpoint', 'place']
                    },
                    fix_age_s: {
                        type: ['integer', 'null'],
                        description: 'Live positions only: seconds since the phone last showed a sign of life.'
                    },
                    passenger_ids: {
                        type: 'array',
                        items: { type: 'string' },
                        description: '`destination` only.'
                    }
                }
            },
            RideCarRoute: {
                type: 'object',
                required: [
                    'driver_id',
                    'seats_used',
                    'seats_total',
                    'total_duration_s',
                    'total_distance_m',
                    'direct_duration_s',
                    'polyline',
                    'polyline_precision',
                    'google_maps_url',
                    'stops'
                ],
                properties: {
                    driver_id: { type: 'string' },
                    seats_used: { type: 'integer', description: 'Riders, not counting the driver.' },
                    seats_total: { type: 'integer', description: 'Seats besides the driver’s own.' },
                    total_duration_s: {
                        type: 'integer',
                        description: 'Start to the end of the route, stops included.'
                    },
                    total_distance_m: { type: 'integer' },
                    direct_duration_s: {
                        type: 'integer',
                        description: 'What the driver would drive alone from their start to their end.'
                    },
                    polyline: { type: 'string', description: 'Encoded polyline of the whole route.' },
                    polyline_precision: {
                        type: 'integer',
                        const: 6,
                        description: 'Decode with 1e6, as OSRM’s polyline6.'
                    },
                    google_maps_url: {
                        type: 'string',
                        description:
                            'A directions link through the stops. Google allows 9 waypoints: past that the middle ones are left out, with a `maps_url_truncated` warning.'
                    },
                    stops: { type: 'array', items: { $ref: '#/components/schemas/RideStop' } }
                }
            },
            RideOptimizeResponse: {
                type: 'object',
                required: [
                    'direction',
                    'mode',
                    'depart_at',
                    'place',
                    'objective_value',
                    'optimal',
                    'routing',
                    'routes',
                    'warnings'
                ],
                properties: {
                    direction: { type: 'string', enum: ['to_place', 'from_place'] },
                    mode: { type: 'string' },
                    depart_at: { type: 'string', format: 'date-time' },
                    place: {
                        type: 'object',
                        properties: {
                            label: { type: 'string' },
                            latitude: { type: 'number' },
                            longitude: { type: 'number' }
                        }
                    },
                    objective_value: { type: 'integer', description: 'The score the plan minimises, in seconds.' },
                    optimal: {
                        type: 'boolean',
                        description:
                            '`false` when the search ran out of time (`solver_timeout`): a good plan, maybe not the best.'
                    },
                    routing: {
                        type: 'string',
                        enum: ['osrm', 'estimate'],
                        description: '`estimate` when any time is a straight-line guess.'
                    },
                    routes: {
                        type: 'array',
                        items: { $ref: '#/components/schemas/RideCarRoute' },
                        description: 'Only the cars that are on the road. A driver who is missing rides as a passenger.'
                    },
                    warnings: {
                        type: 'array',
                        items: {
                            type: 'object',
                            required: ['code', 'message'],
                            properties: {
                                code: {
                                    type: 'string',
                                    enum: [
                                        'stale_gps_location',
                                        'routing_estimated',
                                        'unroutable_location',
                                        'solver_timeout',
                                        'maps_url_truncated'
                                    ]
                                },
                                user_id: { type: 'string' },
                                message: { type: 'string' }
                            }
                        }
                    }
                }
            },
            Error: errorSchema,
            MapboxToken: {
                type: 'object',
                required: ['token', 'expires_at'],
                properties: {
                    token: {
                        type: 'string',
                        description: 'Temporary Mapbox token (`tk.…`). Set it before creating the map.'
                    },
                    expires_at: {
                        type: 'string',
                        format: 'date-time',
                        description: 'When the token stops working. Renew before this.'
                    }
                }
            },
            Profile: {
                type: 'object',
                required: ['id', 'name', 'profile_picture_url', 'role', 'home_checkpoint_id'],
                properties: {
                    id: { type: 'string', format: 'uuid' },
                    name: { type: 'string' },
                    profile_picture_url: {
                        type: 'string',
                        format: 'uri',
                        description:
                            'Public Legacy Auth picture URL (`/auth/profile-picture/{id}`); answers 404 when the account has none.'
                    },
                    role: { type: 'string', enum: ['user', 'admin'] },
                    home_checkpoint_id: {
                        type: ['string', 'null'],
                        format: 'uuid',
                        description: 'The checkpoint picked as home, or `null`.'
                    }
                }
            },
            RosterEntry: {
                type: 'object',
                required: ['user_id', 'username', 'profile_picture_url', 'sharing'],
                properties: {
                    user_id: { type: 'string', format: 'uuid' },
                    username: { type: 'string' },
                    profile_picture_url: {
                        type: 'string',
                        format: 'uri',
                        description:
                            'Public Legacy Auth picture URL (`/auth/profile-picture/{user_id}`); answers 404 when the account has none.'
                    },
                    sharing: {
                        type: 'boolean',
                        description: 'Whether this person shares their location with the caller.'
                    },
                    latitude: { type: 'number' },
                    longitude: { type: 'number' },
                    speed: { type: 'number', description: 'Metres per second.' },
                    heading: {
                        type: ['number', 'null'],
                        description: 'Degrees from north, or `null` when unknown.'
                    },
                    recorded_at: { type: 'string', format: 'date-time' },
                    here_since: {
                        type: 'string',
                        format: 'date-time',
                        description: 'When they arrived at their current place.'
                    },
                    battery_level: { type: 'integer', minimum: 0, maximum: 100 },
                    is_charging: { type: 'boolean' },
                    app_version: {
                        type: ['string', 'null'],
                        description: 'Installed app version the phone last reported.'
                    },
                    tracking_issues: {
                        type: 'array',
                        items: { type: 'string' },
                        description: 'Problems the phone reported, such as a missing permission.'
                    },
                    home_checkpoint_id: {
                        type: ['string', 'null'],
                        format: 'uuid',
                        description:
                            'The checkpoint they picked as home, or `null`. Present even when `sharing` is `false`: checkpoints are public.'
                    },
                    last_seen_at: { type: 'string', format: 'date-time' }
                }
            },
            StreamTicket: {
                type: 'object',
                required: ['ticket'],
                properties: {
                    ticket: { type: 'string', format: 'uuid' }
                }
            },
            LocationSample: {
                type: 'object',
                required: ['coords', 'timestamp'],
                properties: {
                    coords: {
                        type: 'object',
                        required: ['latitude', 'longitude'],
                        properties: {
                            latitude: { type: 'number', minimum: -90, maximum: 90 },
                            longitude: { type: 'number', minimum: -180, maximum: 180 },
                            speed: { type: 'number', description: 'Metres per second.' },
                            heading: {
                                type: ['number', 'null'],
                                description: 'Degrees from north.'
                            },
                            accuracy: { type: 'number', description: 'Horizontal accuracy in metres.' }
                        }
                    },
                    timestamp: {
                        type: 'string',
                        format: 'date-time',
                        description: 'When the fix was taken.'
                    },
                    source: {
                        type: 'string',
                        enum: ['trip_start', 'move', 'trip_end', 'ping', 'heartbeat', 'live'],
                        description: '`live` points are broadcast but never stored.'
                    },
                    battery_level: { type: 'integer', minimum: 0, maximum: 100 },
                    is_charging: { type: 'boolean' },
                    app_version: {
                        type: 'string',
                        description: 'Installed app version, e.g. `1.9.2`. Leaving it out keeps the last report.'
                    },
                    tracking_issues: {
                        type: 'array',
                        description:
                            'Phone settings that currently block or delay location updates, sent on the newest point of an upload. `[]` means nothing is wrong; leaving the field out keeps the last report. Unknown codes are dropped.',
                        items: {
                            type: 'string',
                            enum: [
                                'location_services_off',
                                'location_permission',
                                'background_location',
                                'precise_location',
                                'battery_optimization'
                            ]
                        }
                    }
                }
            },
            LocationUploadResult: {
                type: 'object',
                required: ['received', 'stored', 'live_ttl_s'],
                properties: {
                    received: { type: 'integer' },
                    stored: { type: 'integer' },
                    live_ttl_s: {
                        type: 'integer',
                        description: 'Seconds to stay in realtime mode; `0` when nobody is watching.'
                    },
                    device_token: {
                        type: 'string',
                        description:
                            'Replacement device token when the presented one was due for rotation. A copied retired token is consumed instead, with no replacement issued. Only present for opted-in uploads.'
                    }
                }
            },
            HistoryPoint: {
                type: 'object',
                properties: {
                    latitude: { type: 'number' },
                    longitude: { type: 'number' },
                    speed: { type: 'number' },
                    heading: { type: ['number', 'null'] },
                    accuracy: { type: 'number' },
                    recorded_at: { type: 'string', format: 'date-time' }
                }
            },
            Trip: {
                type: 'object',
                properties: {
                    start_at: { type: 'string', format: 'date-time' },
                    end_at: { type: 'string', format: 'date-time' },
                    duration_seconds: { type: 'integer' },
                    distance_meters: { type: 'number' },
                    avg_speed: { type: 'number' },
                    top_speed: { type: 'number' },
                    point_count: { type: 'integer' },
                    points: {
                        type: 'array',
                        items: { $ref: '#/components/schemas/HistoryPoint' }
                    }
                }
            },
            Stop: {
                type: 'object',
                properties: {
                    start_at: { type: 'string', format: 'date-time', description: 'When they arrived.' },
                    end_at: { type: 'string', format: 'date-time', description: 'When the next trip left.' },
                    duration_seconds: { type: 'integer' },
                    latitude: { type: 'number' },
                    longitude: { type: 'number' },
                    point_count: { type: 'integer' }
                }
            },
            HistoryResponse: {
                type: 'object',
                required: ['user_id', 'profile_picture_url', 'from', 'to', 'truncated', 'sessions', 'stops'],
                properties: {
                    user_id: { type: 'string', format: 'uuid' },
                    profile_picture_url: {
                        type: 'string',
                        format: 'uri',
                        description: 'Public Legacy Auth picture URL for the user.'
                    },
                    from: { type: 'string', format: 'date-time' },
                    to: { type: 'string', format: 'date-time' },
                    truncated: {
                        type: 'boolean',
                        description:
                            'True when the window held more than 100000 points, so only the newest ones are returned.'
                    },
                    sessions: {
                        type: 'array',
                        items: { $ref: '#/components/schemas/Trip' }
                    },
                    stops: {
                        type: 'array',
                        items: { $ref: '#/components/schemas/Stop' }
                    }
                }
            },
            LeaderboardEntry: {
                type: 'object',
                properties: {
                    user_id: { type: 'string', format: 'uuid' },
                    username: { type: 'string' },
                    profile_picture_url: {
                        type: 'string',
                        format: 'uri',
                        description: 'Public Legacy Auth picture URL for the user.'
                    },
                    rank: { type: 'integer' },
                    distance_meters: { type: 'number' },
                    duration_seconds: { type: 'integer' },
                    avg_speed: { type: 'number' },
                    top_speed: { type: 'number' },
                    trip_count: { type: 'integer' }
                }
            },
            LeaderboardResponse: {
                type: 'object',
                required: ['from', 'to', 'entries'],
                properties: {
                    from: { type: 'string', format: 'date-time' },
                    to: { type: 'string', format: 'date-time' },
                    entries: {
                        type: 'array',
                        items: { $ref: '#/components/schemas/LeaderboardEntry' }
                    }
                }
            },
            Checkpoint: {
                type: 'object',
                required: [
                    'id',
                    'name',
                    'emoji',
                    'latitude',
                    'longitude',
                    'radius_m',
                    'created_by',
                    'created_at',
                    'updated_at',
                    'can_edit'
                ],
                properties: {
                    id: { type: 'string', format: 'uuid' },
                    name: { type: 'string' },
                    emoji: {
                        type: 'string',
                        description: 'One emoji shown on the map and in checkpoint lists, or an empty string.'
                    },
                    latitude: { type: 'number' },
                    longitude: { type: 'number' },
                    radius_m: { type: 'integer', minimum: 10, maximum: 250 },
                    created_by: { type: 'string', format: 'uuid' },
                    created_at: { type: 'string', format: 'date-time' },
                    updated_at: { type: 'string', format: 'date-time' },
                    can_edit: {
                        type: 'boolean',
                        description: 'Whether the caller created it or is an admin.'
                    }
                }
            },
            CheckpointInput: {
                type: 'object',
                required: ['name', 'latitude', 'longitude', 'radius_m'],
                properties: {
                    name: {
                        type: 'string',
                        maxLength: 60,
                        description: 'Up to 60 characters, unique ignoring case.'
                    },
                    emoji: {
                        type: 'string',
                        description:
                            'One emoji (or an empty string) shown with the name. Omit it on update to keep the stored emoji.'
                    },
                    latitude: { type: 'number', minimum: -90, maximum: 90 },
                    longitude: { type: 'number', minimum: -180, maximum: 180 },
                    radius_m: { type: 'integer', minimum: 10, maximum: 250, description: 'Radius in metres.' }
                }
            },
            CheckpointNotifications: {
                type: 'object',
                required: ['enabled', 'push_available', 'checkpoints', 'users'],
                properties: {
                    enabled: { type: 'boolean', default: false },
                    push_available: { type: 'boolean', description: 'The server is configured to send mobile pushes.' },
                    checkpoints: {
                        type: 'array',
                        items: {
                            type: 'object',
                            required: ['id', 'name', 'emoji'],
                            properties: {
                                id: { type: 'string', format: 'uuid' },
                                name: { type: 'string' },
                                emoji: { type: 'string' }
                            }
                        }
                    },
                    users: {
                        type: 'array',
                        items: {
                            type: 'object',
                            required: ['id', 'name', 'include_new_checkpoints', 'checkpoint_ids'],
                            properties: {
                                id: { type: 'string' },
                                name: { type: 'string' },
                                include_new_checkpoints: { type: 'boolean' },
                                checkpoint_ids: { type: 'array', items: { type: 'string', format: 'uuid' } }
                            }
                        }
                    }
                }
            },
            Sharing: {
                type: 'object',
                required: ['hidden_from'],
                properties: {
                    hidden_from: {
                        type: 'array',
                        items: { type: 'string', format: 'uuid' },
                        description: 'People who cannot see this caller’s location.'
                    }
                }
            },
            DeviceRegistration: {
                type: 'object',
                properties: {
                    platform: { type: 'string', enum: ['android', 'ios'] },
                    replaces: {
                        type: 'string',
                        description: 'A previous device id to revoke.'
                    }
                }
            },
            DeviceCredentials: {
                type: 'object',
                required: ['device_id', 'device_token'],
                properties: {
                    device_id: { type: 'string' },
                    device_token: { type: 'string' }
                }
            },
            AndroidRelease: {
                type: 'object',
                properties: {
                    version_code: { type: 'integer' },
                    version_name: { type: 'string' },
                    apk_url: { type: 'string', format: 'uri' },
                    sha256: { type: 'string' },
                    size: { type: 'integer' },
                    notes: { type: 'string' },
                    published_at: { type: 'string', format: 'date-time' },
                    min_supported_code: { type: 'integer' },
                    channel: {
                        type: 'string',
                        enum: ['stable', 'nightly'],
                        description: 'Only set on the nightly endpoint.'
                    },
                    commit: {
                        type: 'string',
                        description: 'Short commit hash of the nightly build; only on the nightly endpoint.'
                    }
                }
            },
            ApiTokenSummary: {
                type: 'object',
                required: ['id', 'name', 'scope', 'token_hint', 'allowed_ips', 'created_at'],
                properties: {
                    id: { type: 'string', format: 'uuid' },
                    name: { type: 'string' },
                    scope: { type: 'string', enum: ['read', 'write'] },
                    token_hint: { type: 'string' },
                    allowed_ips: {
                        type: 'array',
                        items: { type: 'string' },
                        description:
                            'Addresses or CIDR prefixes allowed to use the token, as written by their owner. Empty means the token works from anywhere.'
                    },
                    created_at: { type: 'string', format: 'date-time' },
                    last_used_at: { type: ['string', 'null'], format: 'date-time' },
                    rotated_at: { type: ['string', 'null'], format: 'date-time' }
                }
            },
            AuditedApiToken: {
                allOf: [
                    { $ref: '#/components/schemas/ApiTokenSummary' },
                    {
                        type: 'object',
                        required: ['user_id', 'user_name'],
                        properties: {
                            user_id: { type: 'string' },
                            user_name: { type: 'string', description: 'The owner’s display name.' }
                        }
                    }
                ]
            },
            CreatedApiToken: {
                allOf: [
                    { $ref: '#/components/schemas/ApiTokenSummary' },
                    {
                        type: 'object',
                        required: ['token'],
                        properties: {
                            token: {
                                type: 'string',
                                description: 'The secret. Returned only by this response.'
                            }
                        }
                    }
                ]
            },
            ApiTokenRequest: {
                type: 'object',
                required: ['id', 'method', 'path', 'status_code', 'created_at'],
                properties: {
                    id: { type: 'string', description: 'Cursor for paging.' },
                    method: { type: 'string' },
                    path: { type: 'string', description: 'Path only; the query string is never stored.' },
                    status_code: { type: 'integer' },
                    client_ip: {
                        type: ['string', 'null'],
                        description: 'The address the token was used from.'
                    },
                    user_agent: { type: ['string', 'null'] },
                    duration_ms: { type: ['integer', 'null'] },
                    created_at: { type: 'string', format: 'date-time' }
                }
            },
            ApiTokenRequestPage: {
                type: 'object',
                required: ['requests', 'has_more'],
                properties: {
                    requests: {
                        type: 'array',
                        items: { $ref: '#/components/schemas/ApiTokenRequest' }
                    },
                    has_more: { type: 'boolean' },
                    next_before: {
                        type: ['string', 'null'],
                        description: 'Pass back as `before` for the next page; null on the last one.'
                    }
                }
            },
            CreateApiToken: {
                type: 'object',
                required: ['scope'],
                properties: {
                    name: { type: 'string', maxLength: 60, description: 'A label.' },
                    scope: { type: 'string', enum: ['read', 'write'], description: 'What the token may do.' }
                }
            },
            UpdateApiToken: {
                type: 'object',
                required: ['allowed_ips'],
                properties: {
                    allowed_ips: {
                        type: 'array',
                        maxItems: 32,
                        items: { type: 'string', description: 'An IPv4 or IPv6 address, or `<address>/<prefix>`.' },
                        description: 'Replaces the list. An empty list means the token may be used from anywhere.'
                    }
                }
            }
        },
        responses: {
            BadRequest: errorResponse('The request is malformed; `error` says what is wrong.'),
            Unauthorized: errorResponse('Missing, invalid, rotated or deleted credentials.'),
            Forbidden: errorResponse(
                'The credential is valid but may not do this: a read-only token, a session-only endpoint, a person who hides from you (`not_sharing`), or an account without tracker access.'
            ),
            InternalError: errorResponse('Something broke on our side. Retry later.')
        }
    }
};
