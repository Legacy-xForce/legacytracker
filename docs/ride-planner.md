# Group ride planner: running OSRM

`POST /api/v1/rides/optimize` plans who drives whom. It needs road travel times, which come from a self-hosted
[OSRM](https://project-osrm.org/) (`osrm-routed`). The design of the feature itself is in
[`group-ride-planner.md`](group-ride-planner.md); this page is only about running the routing engine.

Without OSRM the endpoint still works: it falls back to straight-line estimates (distance × 1.3 at 45 km/h) and says
so (`routing: "estimate"` plus a `routing_estimated` warning). That is good enough for a demo and wrong for real
trips, so production should run OSRM before the server version that ships the endpoint is deployed.

## What runs

| Piece | What it does |
|---|---|
| `osrm-prep` | One-shot job. Downloads the extract and turns it into routing data (`osrm-extract`, `osrm-partition`, `osrm-customize`, the MLD pipeline). Writes to a named volume. Run it again to refresh the map. |
| `osrm` | `osrm-routed --algorithm mld`, serving `/table/v1/driving` and `/route/v1/driving` from that volume. |

The tracker server reaches it at `OSRM_URL`. Like the database, OSRM has **no published port**: it is only reachable
inside the Docker network. Nothing about a location is secret from it, but it has no authentication.

## Which map

Geofabrik's **Italy / Centro** extract (Tuscany, Umbria, Marche and Lazio):
`https://download.geofabrik.de/europe/italy/centro-latest.osm.pbf` (a dated copy, `centro-YYMMDD.osm.pbf`, is
published next to it and is what to use when you want a reproducible build).

A trip that starts or ends outside the extract has no road there. OSRM snaps such a point to the nearest road it
knows; the server refuses to trust a snap farther than 2 km and treats the point as unroutable, so that pair of
points is estimated and the response carries an `unroutable_location` warning for that person. For a group that
sometimes drives to Emilia-Romagna or Liguria, use the matching extract too, or the combined `italia` one, which is
much larger.

## What it costs

Measured on the real `centro-261214` extract (389 MB `.osm.pbf`, OSRM `osrm-backend:latest`, MLD):

| | |
|---|---|
| `osrm-prep`, whole pipeline | about 2 minutes (extract 60 s, partition 15 s, customize 1 s) |
| RAM while preparing | **peak 3.7 GB** (extract). Give the job 4 GB or more; the running service does not need it |
| Data on disk | about 1.0 GB (`centro.osrm.*`), plus the 389 MB download while the job runs |
| `osrm-routed` RAM | about 670 MB resident for this extract |
| A 4-point `/table` call | about 20 ms; the planner's whole cold request (matrix, solve and one `/route` per car) is about 25 ms, a repeated one about 6 ms thanks to the matrix cache |

Check the VPS has the headroom for the prep job *at the moment you run it*: the 3.7 GB peak is what stops a small
host. The service afterwards fits comfortably in the `mem_limit: 2g` below. If the VPS is tight, run the prep job on
another machine and copy the volume.

## Compose

Add to the `~/legacy` compose project on the VPS (the same project as `tracker-db`). The prep job is run on demand,
not at every `up`:

```yaml
services:
  osrm-prep:
    image: ghcr.io/project-osrm/osrm-backend:latest
    profiles: ["prep"]            # docker compose --profile prep run --rm osrm-prep
    volumes:
      - legacy_osrm_data:/data
    entrypoint: ["/bin/sh", "-c"]
    command:
      - |
        set -e
        cd /data
        wget -O centro.osm.pbf https://download.geofabrik.de/europe/italy/centro-latest.osm.pbf
        osrm-extract -p /opt/car.lua centro.osm.pbf
        osrm-partition centro.osrm
        osrm-customize centro.osrm
        rm centro.osm.pbf

  osrm:
    image: ghcr.io/project-osrm/osrm-backend:latest
    restart: unless-stopped
    command: osrm-routed --algorithm mld --max-table-size 100 /data/centro.osrm
    volumes:
      - legacy_osrm_data:/data:ro
    # No `ports:`. Only the tracker container talks to it.
    mem_limit: 2g

volumes:
  legacy_osrm_data:
```

And in the tracker server's environment (`~/legacy/tracker/.env`):

```
OSRM_URL=http://osrm:5000
```

`--max-table-size 100` is far above what the planner asks for (at most 15 people, two points each, plus the place:
31 points).

The `:latest` tag is convenient; pin a version (for example `v5.27.1`) once it works, so a refresh does not change
the routing engine under you. Extracts made by one major version cannot be served by another, so re-run `osrm-prep`
whenever the image changes.

## Refreshing the map

OpenStreetMap changes daily, a friend group does not need that. Re-run the prep job when roads you care about change,
or about once a month:

```bash
docker compose --profile prep run --rm osrm-prep
docker compose restart osrm
```

The old data stays in place until the prep job overwrites it, so a failed download leaves the running service alone
only if the failure happens before `osrm-extract` starts; if in doubt, take a copy of the volume first.

## Health

```bash
# from a container on the same network
curl -s 'http://osrm:5000/route/v1/driving/11.2558,43.7696;10.4017,43.7228?overview=false' | head -c 300
# "code":"Ok" and one route about 100 km / 1 h 10 min
```

The tracker server logs `[routing] OSRM is not set` at start when `OSRM_URL` is empty, and `[routing] OSRM /table
failed; estimating` for every failed call. After three failures in a row it stops calling OSRM for 30 seconds, then
tries once more.

## Limits worth knowing

- **No traffic.** OSRM answers with free-flow driving times. A trip at 08:30 on a weekday will take longer than it
  says. The plan is ordered by these numbers, so it stays sensible, but the ETAs are optimistic.
- **Car profile only.** `/opt/car.lua`; no ferries unless the profile allows them, no toll avoidance.
- **Snap distance.** A point more than 2 km from any road is not routed (see above).

## Trying it locally

You do not need the VPS. With a downloaded extract in an empty directory:

```bash
mkdir osrm-data && cp centro-*.osm.pbf osrm-data/centro.osm.pbf && cd osrm-data
IMG=ghcr.io/project-osrm/osrm-backend:latest
docker run --rm -v "$PWD:/data" $IMG osrm-extract -p /opt/car.lua /data/centro.osm.pbf
docker run --rm -v "$PWD:/data" $IMG osrm-partition /data/centro.osrm
docker run --rm -v "$PWD:/data" $IMG osrm-customize /data/centro.osrm
docker run -d --name osrm -p 127.0.0.1:5000:5000 -v "$PWD:/data" $IMG \
  osrm-routed --algorithm mld --max-table-size 100 /data/centro.osrm
```

then start the tracker server with `OSRM_URL=http://127.0.0.1:5000` (and a throwaway database, see the Gotchas in
`CLAUDE.md`). Publishing the port on `127.0.0.1` is for your machine only; do not do it in production.
