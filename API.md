# ICE portal API notes

Undocumented. DB publishes nothing; everything here is from probing the portal on board (autumn 2026, a BR 403 trainset) and from community code:

- `felix-zenk/iceportal-apis` (Python, archived 2024-07-11, now a thin wrapper)
- `felix-zenk/onboardapis` (its successor, active, last push 2026-04-14): `onboardapis/train/de/db/apis.py` and `interfaces.py`
- [numynox/nexus PR 97](https://github.com/numynox/nexus/pull/97) and [klegul/train-scripts-argos PR 2](https://github.com/klegul/train-scripts-argos/pull/2): the newer trip format. Bordbar's support for it is built from these two, and matched a BR 412 trainset in December 2026

Train data comes only over WIFIonICE. No auth, no CORS headers.

## Which portal answers

| Portal | `/api1/rs/status` | `/api1/rs/trip` | `/api1/rs/tripInfo/trip` |
|---|---|---|---|
| Older | JSON | 404 | JSON, nested, with distances |
| Newer | JSON, fewer fields | JSON, flat, no distances | 404 |
| "ICEPortal light" | 200, empty | 200, empty | 200, empty |

The light portal gives every `/api1` path an empty 200. It sits on DB's public address, and on some trains the onboard DNS hands out that same address although the train has its own server with data. That server is at `172.18.1.110`; it answers only when the `Host` header says `iceportal.de`, and shows a valid certificate for that name. So when `iceportal.de` has no train data, Bordbar asks `172.18.1.110` directly and believes it only with that certificate.

If neither has data, an empty answer still does not tell whether you are on a train. Bordbar then says "No train data"; it says "Not on ICE WiFi" only when nothing answers.

Bordbar asks `trip` first and falls back to `tripInfo/trip` on a 404, an empty or an unreadable answer.

## Endpoints

| Path | Response | What it is |
|---|---|---|
| `/api1/rs/status` | 200 | Speed, GPS, train class/series, trainset (`tzn`), coach class, WiFi quality, server time |
| `/api1/rs/trip` | 200 on newer trains, 404 on older | Whole journey, newer format (below) |
| `/api1/rs/tripInfo/trip` | 200 on older trains, 404 on newer | Whole journey, older format: stops, times, delays, platforms, distances, delay reasons |
| `/api1/rs/tripInfo/connection/{evaNr}` | 404 | Connecting trains at a stop (`connections` array). 404 for the next stop and for one further ahead; unknown whether it fills in closer to arrival |
| `/api1/rs/pois/map/{lat1}/{lon1}/{lat2}/{lon2}` | 200, empty | Points of interest in a bounding box; returned `{"pois":[]}` for the current area |
| `/api1/rs/page/hoerbuecher` | 200 | Audiobook catalogue page (93 KB CMS JSON), not useful here |
| `/bap/api/bap-service-status` | 404 | At-seat service (1st class). Now redirects to `/bap/api/public/...`, which also 404s |

## Newer trip format

Invented example: `fixtures/newer/trip.json`.

- `displayValue` ("ICE 2000") and `vzn` ("2000") name the train.
- `actualNextStop` is an index into `stops`. When it is absent, klegul's project falls back to `actualCurrentStop`, and so does Bordbar. If neither points at a stop, Bordbar goes by the stop times and the clock.
- `actualFirstStop`, `actualLastStop`: indexes too; they look like the ends of the route, not the last stop passed. `progress`: meaning unconfirmed. Bordbar uses none of the three.
- Per stop: `stationName`, `stationEvaNumber` (may carry a `_suffix`), `scheduledTime` and `actualTime` (ISO 8601, UTC), `scheduledPlatform`, `actualPlatform`, `cancelled`, `additional`, `passengerChangeAllowed`, `eventType` (`DEPARTURE` or `ARRIVAL`).
- `notifications`: only ever seen empty. Bordbar accepts strings, or objects with `text` or `message`, which is a guess.
- One time per stop, no distances, no delays, no trip date. Bordbar takes the delay from actual minus scheduled time, places the stops and the train by travel time, and takes the date from the first stop's scheduled time.
- `status` still has `speed`, but fields such as `wagonClass` and `internet` may be missing, and `vzn` is a number there.

## Fields worth knowing (older format)

- `status.connectivity.{currentState, nextState, remainingTimeSeconds}`: an internet forecast ("WiFi drops to WEAK in 120 s"). onboardapis reads it; it was absent from our status response, so it is train- or route-dependent.
- `status.bapInstalled`: whether at-seat service exists on this train (absent from ours).
- `trip.actualPosition`: unreliable. Read 8.5 km while the train was 60+ km past Südkreuz. onboardapis computes position as `actualPosition + distanceFromLastStop`, which would also have been wrong here; Bordbar uses the last stop's `distanceFromStart + distanceFromLastStop`.
- `trip.stopInfo.actualNext / actualLast / finalStationName`: reliable.
- Times are epoch milliseconds; delays are strings like `"+2"` or `""`.

## Trainset names

ICE trainsets carry city names. onboardapis ships a `tzn` number to name table (`onboardapis/train/de/db/mappings.yaml`, 366 entries, some marked uncertain). The trainset we probed was not in it.
