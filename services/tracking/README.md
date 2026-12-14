# tracking (port 8107)

Track shipments by container (ISO 6346), bill of lading, air waybill (mod-7) or vessel IMO.
Normalized statuses (booked ... delivered), bilingual event timeline, progress %, per-user ownership.

- Deal link (additive): a shipment may carry an optional `deal_id` (rfq deal) on create; it is returned on
  `GET /v1/shipments/{id}` and on the list, and `GET /v1/shipments?deal_id=` narrows the caller's shipments to one
  deal. One shipment per deal per owner (`409 duplicate_deal_shipment`); the lookup is always owner-scoped, so a
  user can never read or reuse another user's deal link. Column + lookup index: migration `0005` (backfilled from
  the stored aggregate).

- Run: `uvicorn ff_tracking.main:app --port 8107`; tests: `../../.venv/bin/python -m pytest -q`
- Contract: `contracts/openapi/tracking.yaml`. Auth: `X-User-Id` (missing -> 401); `X-Internal-Token` checked only if `FF_INTERNAL_TOKEN` is set.
- Providers (`adapters/`): `mock` (default, deterministic timeline that progresses with time) and a licensed-provider stub. No scraping of carrier sites.
- Refresh is throttled: too soon -> 429 `refresh_throttled` with `Retry-After`.

| Env | Default |
|---|---|
| `FF_TRACKING_DATABASE_URL` | `sqlite+aiosqlite:///./tracking.db` |
| `FF_TRACKING_PROVIDER` | `mock` |
| `FF_TRACKING_PROVIDER_API_KEY` | empty |
| `FF_TRACKING_REFRESH_MIN_INTERVAL_SECONDS` | `60` |


## Real providers (Phase 4 prep, OFF by default)
`FF_TRACKING_PROVIDER=http` routes container/B-L to `HttpContainerProvider`, AWB to `HttpAwbProvider`, vessel IMO to
`HttpVesselPositionProvider` (AIS, position + ETA only, official API only). **All wire shapes are UNVERIFIED** and
fixture-driven (`tests/fixtures`); re-check against the licensed provider's docs before enabling. Carrier is detected from
the container owner code (SCAC table, 23 lines) / AWB prefix (57 airlines).
- Normalization (`domain/normalize.py`): status mapping table (ocean codes + IATA Cargo-IMP), UTC timestamps, UN/LOCODE/IATA
  location resolution, dedupe + ordering, milestones (gate_in, loaded, departed, transshipment, arrived, discharged, gate_out,
  delivered), ETA/delay flag (`delayed`, `delay_hours`, `initial_eta`; stale past ETA recomputed to now+24 h).
- Safety: >= 3 s per host, response cache, honest User-Agent, cooldown after errors, no retries/bypass. Kill switch:
  `FF_TRACKING_KILL_SWITCH=1` (or `FF_TRACKING_CONTAINER_DISABLED` / `_AWB_DISABLED` / `_VESSEL_DISABLED`). On any failure
  the answer degrades to the mock with `warning` (`provider_unavailable:<reason>`); real events already held are never
  overwritten by mock data. `FF_TRACKING_FALLBACK_TO_MOCK=false` returns 502 instead.
- Background refresh (`jobs.py`, `FF_TRACKING_REFRESH_JOB_ENABLED=true`): refreshes non-delivered shipments at most every
  `FF_TRACKING_REFRESH_JOB_INTERVAL_HOURS` (default 6) and writes `tracking_outbox` rows (`status_changed`,
  `shipment_delayed`; unique `dedupe_key` => once per change). Notifications integration: `docs/requests/tracking-notify.md`.

| Extra env | Default |
|---|---|
| `FF_TRACKING_{CONTAINER,AWB,VESSEL}_BASE_URL` / `_API_KEY` | empty (env only, never logged) |
| `FF_TRACKING_HTTP_MIN_INTERVAL_SECONDS` / `_HTTP_CACHE_TTL_SECONDS` | `3` / `3600` |
| `FF_TRACKING_FALLBACK_TO_MOCK` | `true` |
| `FF_TRACKING_REFRESH_JOB_{ENABLED,INTERVAL_HOURS,POLL_SECONDS,BATCH_SIZE}` | `false` / `6` / `600` / `50` |

## Ops (logging / readiness)
`GET /ready` (unauthenticated, exempt from the internal token): 503 when the database is unreachable. Each request emits one JSON log line on stdout (`ts, level, service, request_id, method, path` (route template), `status, duration_ms, user_id`); never query strings, tokens or Authorization. `X-Request-Id` is accepted (safe charset, <=64 chars) or generated and echoed back. `FF_LOG_FORMAT=text` for dev. Code: `obs.py` (self-contained copy).

## Notifications relay (`relay.py`, OFF by default)
`FF_TRACKING_NOTIFY_RELAY=on` + `FF_TRACKING_NOTIFY_BASE_URL` starts a loop that POSTs undelivered `tracking_outbox` rows (id order,
batches <= 100) to notifications `POST /v1/internal/tracking-events` with `X-Internal-Token` (`FF_INTERNAL_TOKEN`). `created`/`duplicate`
-> `delivered_at`; `invalid` -> dead at once (kept, `last_error`); batch failure / missing result -> `attempts+1`, exponential backoff
(`next_attempt_at`), dead after max attempts. HTTP sits behind `NotifyClient` (`HttpNotifyClient`, `MockNotifyClient` for tests).
Migration `0003` adds `attempts, next_attempt_at, dead_at, last_error`. Status: `GET /v1/internal/outbox-status` (counters).

| Env | Default |
|---|---|
| `FF_TRACKING_NOTIFY_RELAY` | `off` |
| `FF_TRACKING_NOTIFY_BASE_URL` | empty (relay stays off with a warning) |
| `FF_TRACKING_NOTIFY_{BATCH_SIZE,MAX_ATTEMPTS}` | `100` / `8` |
| `FF_TRACKING_NOTIFY_BACKOFF_{BASE,MAX}_SECONDS` | `30` / `3600` |
| `FF_TRACKING_NOTIFY_{POLL,TIMEOUT}_SECONDS` | `30` / `10` |

## Environment reference (complete)
Every setting in `src/ff_tracking/config.py` (`Settings`, case-insensitive env names; empty values count as unset). Secrets are never defaulted.

| Variable | Default |
|---|---|
| `FF_TRACKING_DATABASE_URL` | sqlite+aiosqlite:///./tracking.db |
| `FF_TRACKING_DB_AUTO_CREATE` | unset |
| `FF_TRACKING_PROVIDER` | mock |
| `FF_TRACKING_PROVIDER_API_KEY` | unset |
| `FF_TRACKING_REFRESH_MIN_INTERVAL_SECONDS` | 60 |
| `FF_TRACKING_INTERNAL_TOKEN` | unset |
| `FF_TRACKING_CONTAINER_BASE_URL` | unset |
| `FF_TRACKING_CONTAINER_API_KEY` | unset |
| `FF_TRACKING_AWB_BASE_URL` | unset |
| `FF_TRACKING_AWB_API_KEY` | unset |
| `FF_TRACKING_VESSEL_BASE_URL` | unset |
| `FF_TRACKING_VESSEL_API_KEY` | unset |
| `FF_TRACKING_HTTP_MIN_INTERVAL_SECONDS` | 3.0 |
| `FF_TRACKING_HTTP_CACHE_TTL_SECONDS` | 3600.0 |
| `FF_TRACKING_FALLBACK_TO_MOCK` | True |
| `FF_TRACKING_REFRESH_JOB_ENABLED` | False |
| `FF_TRACKING_REFRESH_JOB_INTERVAL_HOURS` | 6.0 |
| `FF_TRACKING_REFRESH_JOB_POLL_SECONDS` | 600.0 |
| `FF_TRACKING_REFRESH_JOB_BATCH_SIZE` | 50 |
| `FF_TRACKING_NOTIFY_RELAY` | off |
| `FF_TRACKING_NOTIFY_BASE_URL` | unset |
| `FF_TRACKING_NOTIFY_BATCH_SIZE` | 100 |
| `FF_TRACKING_NOTIFY_MAX_ATTEMPTS` | 8 |
| `FF_TRACKING_NOTIFY_BACKOFF_BASE_SECONDS` | 30.0 |
| `FF_TRACKING_NOTIFY_BACKOFF_MAX_SECONDS` | 3600.0 |
| `FF_TRACKING_NOTIFY_POLL_SECONDS` | 30.0 |
| `FF_TRACKING_NOTIFY_TIMEOUT_SECONDS` | 10.0 |

Also read from the environment: `FF_LOG_FORMAT` (`text` for dev; JSON by default), `FF_ENV=production` refuses to start without `FF_INTERNAL_TOKEN` (see `docs/OPS.md`).

Read straight from the environment (not in `Settings`): kill switches `FF_TRACKING_KILL_SWITCH` (all HTTP adapters) and `FF_TRACKING_HTTP_DISABLED`, `FF_TRACKING_CONTAINER_DISABLED`, `FF_TRACKING_AWB_DISABLED`, `FF_TRACKING_VESSEL_DISABLED` (per adapter).

## Identifiers, carrier directory, status tables (offline)
- Validators (`domain/validators.py`): ISO 6346 container check digit, AWB mod-7 (separators `- . / space` tolerated), tolerant B/L (strips "B/L No.:" labels; digit-only numbers accepted). Invalid input returns `suggestions` (max 3 valid numbers one typo away: O/0, I/1, S/5, B/8 ...).
- `data/carrier_directory.json` (+ `domain/directory.py`): ~45 ocean carriers/forwarders (SCAC, BIC owner prefixes, B/L prefixes) and ~69 airlines (3-digit AWB prefix). INDICATIVE, `as_of` 2026-10; `confidence: low` rows are best effort; leasing owner prefixes yield no suggestion. Used for `carrier_suggestion` in `GET /v1/validate/...` and as fallback when a shipment is added without a carrier. Never overrides a carrier the user chose.
- `data/status_map.json`: provider status -> canonical status, default table + per-carrier overrides + generic DCSA profile. Unknown codes are skipped and never change status; a delivered shipment is never reopened (`resolve_status`). Carrier names are UNVERIFIED.

## Reference detection

`GET /v1/references/detect?q=` (1-64 chars, otherwise 422) guesses whether free text is a container, AWB, vessel IMO or B/L
number using `domain/detect.py` and the existing validators. Local only, no network, linear-time regexes on a 64-char
input. Response: `{candidates: [{type, confidence: high|medium|low, normalized, note}]}`; `[]` for garbage. `high` only when
exactly one type fits (and, for B/L, a known carrier prefix with a matching shape); overlapping shapes are capped at `medium`.
Gateway passthrough: see `docs/requests/gateway-tracking-detect.md`.
