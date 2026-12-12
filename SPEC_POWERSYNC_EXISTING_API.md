# POS App: Adding PowerSync, Keeping MongoDB and the Existing API

## Purpose

Take the baseline (`main`, see `SPEC.md`) and make the terminal work offline with PowerSync, while:

- keeping MongoDB as the source of truth, with the same collections, validators and indexes
- keeping the Express API as the only write path: the app's mutation uploader calls the existing `POST /api/sales`
- keeping the refund rule (a sale can only be refunded once, else `409`) on the server, unchanged
- keeping the back office as plain `mongosh`. Its changes now reach terminals through change streams, with no Refresh

The diff is what the article walks through, so **aim for the least code that shows the idea**. Production hardening goes in one-line `// Production:` comments, not code. No test-only code in the app or server: drive tests from outside (curl, `mongosh`, `adb`).

Two stacked branches, so each diff stays focused:

- **`powersync-backend`** (off `main`): sections 1–3. The app is unchanged and still works.
- **`powersync-flutter`** (off `powersync-backend`): section 4.

The PowerSync side follows the phase 1 recipe (the content engine's `articles/mongo-flutter/recipe.md`); this spec doesn't re-decide it.

## What changes, in one table

| | Baseline (`main`) | After |
|---|---|---|
| Reads | `GET /api/products`, `GET /api/sales` | Watched queries on local SQLite |
| Writes | `POST /api/sales`; fails offline | Local write → upload queue → mutation uploader → the same `POST` |
| Back-office changes | Seen after Refresh | Change streams → PowerSync → terminal, no action needed |
| Sale and line IDs | The API's `new UUID()` | The device's `uuid()`; the API stores them as BSON `UUID` |
| `sold_at` | Server time | Device time when the sale was rung up |
| Auth | RS256 + JWKS | **Unchanged.** PowerSync reads the same JWKS |
| MongoDB | Collections, validators, indexes | Plus post-images on the three synced collections, a `powersync` role and user, and a `powersync_storage` user (`db/powersync.js`). App collections unchanged |
| Infra | MongoDB + API | Plus the PowerSync Service. Its bucket storage is a second database (`powersync_storage`) on the same replica set |

## 1. MongoDB (`powersync-backend`)

- The replica set is already there (transactions need it on `main`). MongoDB 7.0 or later; the repo runs 8.0 with access control on, so the `powersync` role is enforced.
- `db/powersync.js`, the DBA's checklist (mongo-rs-init runs it after `db/init.js` on an empty volume; on an existing one, run it by hand as an admin):
  - `collMod … changeStreamPreAndPostImages: { enabled: true }` on `products`, `sales`, `sale_lines`.
  - Role `powersync` on `pos`: `listCollections`, `find`, `changeStream` on the database; `createCollection`, `dropCollection`, `find`, `changeStream`, `insert`, `update`, `remove` on `_powersync_checkpoints`. No `collMod`: the DBA sets post-images, and the Service runs with `post_images: read_only`.
  - User `powersync` (that role) in `pos`; user `powersync_storage` (`readWrite`, `dbAdmin`) in `powersync_storage`.
  - The Service creates `_powersync_checkpoints` itself; the DBA doesn't.
- No changes to the app's collections.
- **Deviation (the `.env` convention):** the `powersync` and `powersync_storage` passwords are literal local-development credentials, `powersync`, in both `db/powersync.js` and `powersync/service.yaml`, and aren't in `.env`. The article quotes both files; reading env would make the DBA's script depend on how it's run; and each pair must match. Every other password comes from `.env`. (The convention's exception names only the replication user; the storage user is the same case: created by the same script, used by the same file.)
- **Deviation (the schema file names):** `db/init.js` and `db/powersync.js` (mongosh), not `.sql`: MongoDB has no SQL. Same roles: the schema on an empty volume, and the DBA's checklist.

**Acceptance criteria**
- `db.getSiblingDB('pos').getCollectionInfos().filter((c) => c.options?.changeStreamPreAndPostImages?.enabled).map((c) => c.name)` lists `products`, `sales`, `sale_lines` (and `_powersync_checkpoints` once the Service has started).
- `db.getSiblingDB('pos').getRole('powersync', { showPrivileges: true })` shows exactly the two privilege entries.

## 2. PowerSync Service (`powersync-backend`)

- `powersync`: `journeyapps/powersync-service:1.31.1`, config in `./powersync`, published on host port **8090**. Depends on `mongo-rs-init` done and `server` started.
- `powersync/service.yaml`: `type: mongodb`, `uri: mongodb://powersync:…@mongo:27017/pos`, `post_images: read_only`; storage `type: mongodb`, `uri: mongodb://powersync_storage:…@mongo:27017/powersync_storage`; `client_auth.jwks_uri: http://server:8081/.well-known/jwks.json`, `audience: ["pos-api"]`. **No admin credentials** in the Service's config.
- `powersync/sync-config.yaml` (Sync Streams, edition 3):
  - `catalog`: `SELECT *, _id AS id FROM products WHERE active = true`, auto-subscribed. Taking a product off sale removes it from terminals.
  - `store_sales`: `sales` and `sale_lines` `WHERE store_id = auth.parameter('store_id')`, both `SELECT *, _id AS id`, auto-subscribed. Partitioned by the `store_id` field on each collection, no join. `// Production:` this grows forever.
  - `_id AS id` is required on MongoDB.
- Wire formats (edition 3): BSON `UUID` → lowercase dashed text; `Decimal128` → text with its stored scale (`"4.50"`); `Date` → `YYYY-MM-DDThh:mm:ss.sssZ`; `true` → `1`; Int32 → integer.

**Acceptance criteria**
- `powersync` becomes healthy; its log shows the snapshot of the three collections, then `Activated new replication stream`. No `not authorized` errors.
- An API token is accepted by `POST /sync/stream`; a garbage token gets `401`.
- The raw stream (`raw_data: true`) shows the wire formats above.

## 3. Server change (`powersync-backend`)

`POST /api/sales` accepts the device's IDs and time, and is safe to repeat. Nothing else changes: no auth change, no new endpoint, `GET`s kept (the article says "your API stays").

- Request gains optional `id`, `sold_at` (ISO UTC) and a line `id`. Money may come as a string (`"9.00"`, the new app) or a number (old app versions); both go through `Decimal128.fromString(String(v))`. Old app versions that don't send IDs still work: the API generates them, and the server's clock sets `sold_at`.
- Order:
  1. **If a sale with this `id` exists, return `200` before any business rule.** A retried refund must not get *"This sale was already refunded."* for itself.
  2. The refund rule, unchanged (`404` same-store check, then the unique partial index).
  3. Insert the sale and its lines in one transaction. On duplicate key error 11000, **look the ID up first**: if it exists, a concurrent copy of the same request got in first → `200`. Only then does an 11000 on `original_sale_id` mean `409`. (A concurrent copy of the same refund violates both `_id` and the refund index, and which one MongoDB reports isn't documented.) Concurrent copies may also surface as write conflicts, which `withTransaction` retries until they become an 11000.
- `// Production:` comments, not code: an ID that exists for another store or terminal (return `400`), checking `sold_at` against a wrong device clock, validating the request.

**Acceptance criteria** (curl)
- Same `id` twice: `201`, then `200`. One document in `sales`, one set of lines.
- Five concurrent copies of a new sale: one `201`, the rest `200`, one document.
- Refund `R1` of sale `S`: `201`. Retry `R1`: `200`. A new refund `R2` of `S`: `409`.
- Five concurrent copies of one new refund: one `201`, the rest `200`, one refund. (Never a `409` for its own copy.)
- Five concurrent *different* refunds of one sale: one `201`, four `409`, one refund.
- `sold_at` 3 hours ago is stored as given (UTC); `"9.00"` / `"4.50"` are stored as `Decimal128('9.00')` / `Decimal128('4.50')`.
- A request without `id`/`sold_at` behaves exactly as on `main`.
- The unchanged `main` app works against this API.

## 4. App (`powersync-flutter`)

- Dependencies `powersync` 2.6.5, `path_provider`, `path`. `powerSyncUrl = 'http://10.0.2.2:8090'`.
- **Schema** (`lib/schema.dart`): only the columns the app reads. `products(sku, name, price real)`, `sales(terminal_id, sold_at, total real, kind, original_sale_id)`, `sale_lines(sale_id, product_id, qty integer, unit_price real)`. `Decimal128` syncs as text and the client casts it, so money columns are `real`.
- **Database:** one `PowerSyncDatabase` (`pos.db` in `getApplicationSupportDirectory()`), opened in `main()`, connected at startup (not awaited) with a `ConnectRequest`:
  - `endpoint`: `powerSyncUrl`.
  - `authenticator`: `ApiAuthenticator`, an `Authenticator` whose `resolveCredentials()` returns the API's own token (cached in `Api`, fetched on first use) and whose `invalidateCredentials()` clears it.
  - `uploader`: `MutationUploader(saleUploader.upload)`.
  - Works offline; keeps retrying.
- **`SaleUploader.upload`** (the mutation uploader): one local transaction (a sale or refund, plus its lines) → one `POST /api/sales` with the local IDs and `sold_at`, money as strings with two decimals (`toStringAsFixed(2)`: Dart's `opData` holds numbers). Classification: `2xx` applied; `401` the API client already retried with a new token, so throw and let the SDK retry; any other `4xx` rejected and removed from the queue: remember the error for the banner and complete the transaction; network error, timeout or `5xx`: throw, never complete. `// Production:` keep rejected writes (a local-only table or a dead-letter collection on the server).
- **Reads:** `db.watch(...)` streams for the catalog and the recent sales (same SQL shape as the API's `GET /api/sales`), created once in `initState`, rendered with `StreamBuilder`. Remove the Refresh button, the `GET` calls and their models, the load-after-write code and the "couldn't reach the server" path.
- **Writes:** one `writeTransaction` per sale: `SELECT uuid()` for the sale's ID, `uuid()` inside each line's `INSERT`, `sold_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')` (the replicated format, so local and synced rows sort together). A refund is one `INSERT`. No HTTP call, no error path for the network.
- **Status line** (ID `sync_status`), no count: *"Offline."* / *"Offline. Changes pending."* / *"Changes pending."* (connected but uploads failing), hidden otherwise. Connected from `db.statusStream`; pending = `SELECT EXISTS(SELECT 1 FROM ps_crud)` watched.
- **Rejection banner** (ID `banner`): *"Refund not saved. This sale was already refunded."* Dismissable; only the latest kept. `// Production:` lost on restart.

## 5. Acceptance checks

Emulator(s), everything in Docker, starting from `docker compose down -v` and a fresh install. "No network" = stop `server` and `powersync` (`docker compose stop server powersync`; start them again with `docker compose start server powersync`).

1. **Online basics.** 8 products. Ring up a sale: it shows at once, uploads, MongoDB has the device's IDs and `sold_at`, stored as BSON `UUID`, `Decimal128` and `Date`, and the synced-back row replaces the local one without a duplicate. No `GET /api/*` in the server log.
2. **Server change shows without refresh.** `db.products.updateOne(… $set: { price: Decimal128('4.75') })` → the new price on screen. Time it (5 runs: min, median, max). Also `active: false` removes the product.
3. **Cold start with no network.** Stop both containers, kill and relaunch: catalog and recent sales show; status *"Offline."*
4. **Record offline.** Ring up 2 sales offline: shown at once, status *"Offline. Changes pending."*, `ps_crud` holds them (`run-as` + `sqlite3`, copying `pos.db-wal` too). Reconnect: they upload in order, the line goes away, MongoDB's `sold_at` = ring-up time, not upload time. Synced-back and not-yet-uploaded sales sort together correctly in Recent sales.
5. **Restart while offline.** As 4, with a kill and relaunch before reconnecting.
6. **Retry safety.** The curl checks in section 3.
7. **Conflict while offline.** Terminal B offline refunds sale `S`; terminal A (online) refunds `S` too. B reconnects: its upload gets the `409`, the banner says *"Refund not saved. This sale was already refunded."*, B's local refund disappears and `S` shows A's refund.
8. **Two devices.** A sale on one terminal shows on the other without any action.
9. **Screenshots** in `docs/screenshots/`: catalog and sales online, offline sale with the status line, cold start offline, the rejection banner, a price change arriving.
10. **Schema-change rehearsal.** Add a nullable `discount` (`Decimal128`) to `sale_lines` on the live system: a document change, not DDL. Log what the validator, the sync stream and the client schema need, and how long it took.

The Service runs with `post_images: read_only` and the `powersync` user from `db/powersync.js` only.

## Out of scope

Upload-only mode, PowerSync Cloud (the article leads with it; the repo self-hosts), drift/ORM layers, a state-management library, attachments, multiple stores, limiting synced sales to a date window (a `// Production:` comment in the sync config), production hardening.
