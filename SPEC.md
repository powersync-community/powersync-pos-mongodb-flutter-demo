# Point-of-Sale App: MongoDB + Node.js/Express (TypeScript) + Flutter (Android)

## Purpose

A small **online-only** point-of-sale (POS) app:

- **Database:** MongoDB 8.0, a single-node replica set with access control on (Docker)
- **Backend:** Node.js 24 + Express 5 REST API in TypeScript, the official `mongodb` driver (no ODM), pnpm
- **App:** Flutter on Android, one screen, running in the emulator

A terminal (an Android device at the counter) shows the store's catalog, builds a cart, and records a sale. It also lists the store's recent sales, from every terminal, and can refund one. The back office changes prices and takes products off sale with `mongosh` against MongoDB (no admin UI).

It is deliberately a plain REST app. It has no local database and no offline support. With the network down, the catalog can't load and a sale can't be recorded. A price change only shows after **Refresh**. Keep it that way: these gaps are what the PowerSync branches fix.

The app, its API contract, seed, screens and test IDs come from the shared POS app spec (the content engine's `doc/app/pos.md`); every client must work against every backend. This file is that spec mapped to this stack. It's written for a coding agent: each section ends with acceptance criteria.

### Where this goes next (context only; don't build any of it)

1. **`main` (this spec):** the online-only REST app.
2. **`powersync-backend`** (stacked on `main`): MongoDB change-stream setup (`db/powersync.js`), the PowerSync Service, Sync Streams, and an idempotent `POST /api/sales`. See `SPEC_POWERSYNC_EXISTING_API.md`.
3. **`powersync-flutter`** (stacked on `powersync-backend`): local SQLite reads and writes through the upload queue.

Some baseline choices exist only so those branches stay small. They're marked **(for later)**. Don't add anything else in anticipation of PowerSync.

## Repository layout

```
/
├── SPEC.md, README.md
├── .env.template          # Local-development settings; copy to .env (gitignored)
├── .github/dependabot.yml # Bumps the image, npm and pub pins
├── docker-compose.yml     # MongoDB, the replica-set init, the API
├── db/rs-init.js          # Starts the replica set, runs init.js on an empty database
├── db/init.js             # Collections, validators, indexes, seed, the API's user (mongosh)
├── server/                # Express API (TypeScript), built in Docker
└── app/                   # Flutter app (Android)
```

## 1. Database

### docker-compose.yml

- Compose project name `mongodb-flutter-pos`, so it runs beside other demos.
- `mongo`: `mongo:8.0.40`, `--replSet rs0 --keyFile … --bind_ip_all`. Multi-document transactions (a sale and its lines) need a replica set; access control on a replica set needs a keyFile, which the entrypoint generates in the data volume on first start (mode 400). The image creates the `root` user from `MONGO_INITDB_ROOT_*` on an empty volume. A `ping` healthcheck (no login needed). **No host port**: the back office uses `docker compose exec mongo mongosh …`.
- `mongo-rs-init`: one-shot, logs in as root, runs `db/rs-init.js`: `rs.initiate` once, waits for a primary, then runs `db/init.js` if `pos` has no collections. Scripts don't go in `/docker-entrypoint-initdb.d`: the image runs those on a temporary standalone mongod before the replica set exists.
- `server`: built from `server/`, port **8081**, starts once `mongo-rs-init` has finished. Its signing key lives in a named volume.
- Every password comes from `.env` (`cp .env.template .env`): `MONGO_ROOT_PASSWORD` (setup only) and `POS_API_PASSWORD` (the API's user). Without one, `docker compose up` stops with "Set … in .env".

### db/init.js

Three collections, one per table of the shared spec (most MongoDB apps would embed the lines in the sale; this app keeps `sale_lines` separate so it matches the other POS guides). `$jsonSchema` validators:

| Collection | Fields |
|---|---|
| `products` | `_id` UUID, `sku` string ≤ 32 (unique index), `name` string ≤ 200, `price` Decimal128, `active` bool |
| `sales` | `_id` UUID, `store_id` UUID, `terminal_id` string ≤ 64, `sold_at` Date (UTC), `total` Decimal128, `kind` `sale` \| `refund`, `original_sale_id` UUID or null |
| `sale_lines` | `_id` UUID, `sale_id`, `store_id`, `product_id` (UUIDs), `qty` Int32, `unit_price` Decimal128 |

- **UUIDs are BSON `UUID` (Binary subtype 4)**, not strings and not ObjectIds. The API generates them with the driver's `new UUID()` (MongoDB has no server-side UUID default; the driver generating `_id` is MongoDB's norm). **(for later)** The device can then supply its own IDs as text, and the API stores them as the same type.
- **Money is `Decimal128`**, never a double. **Times are `Date`** (UTC, milliseconds).
- Indexes: `products.sku` unique; `sales` (`store_id`, `sold_at`); `sale_lines.sale_id`; and **a unique partial index on `sales.original_sale_id` where `kind: 'refund'`**, which is the refund rule's lock (section 2).
- `store_id` is on `sale_lines` as well as `sales`: reporting by store doesn't need a join. **(for later)** It's also the partition key for sync.
- `unit_price` is copied onto the line at sale time. Changing a product's price never changes past sales.
- Seed: 8 products (`LATTE` Latte 4.50, `CAPP` Cappuccino 4.25, `ESP` Espresso 3.00, `DRIP` Drip coffee 2.75, `CROIS` Croissant 3.50, `MUFFIN` Blueberry muffin 3.25, `BAGEL` Bagel 2.95, `OJ` Orange juice 3.95) and one store, `11111111-1111-4111-8111-111111111111`. There's no stores collection: the API puts every terminal in that store.
- Users: `pos_api` (`readWrite` on `pos`), created here with the password from `.env`. The root user is only for setup.

**Acceptance criteria**
- `cp .env.template .env && docker compose up -d --build` on an empty volume creates the three collections, the indexes and 8 active products; `rs.status()` shows one `PRIMARY`.
- `docker compose exec mongo mongosh pos --eval 'db.products.countDocuments()'` (no login) fails with "requires authentication"; as root (`-u root -p "$MONGO_ROOT_PASSWORD" --authenticationDatabase admin`) it prints 8.
- Without `.env`, `docker compose up` fails with the "Set MONGO_ROOT_PASSWORD in .env" message.

## 2. Server (`server/`)

Node.js 24, Express 5, TypeScript compiled with `tsc`, the official `mongodb` driver 7, `jose` for JWTs. pnpm 10 via Corepack (`packageManager` in `package.json`), with `minimumReleaseAge` of 7 days and no dependency install scripts (`pnpm-workspace.yaml`). JSON is snake_case. Errors are `{ "error": "<message>" }`. One log line per request (method, path, status).

### Auth

Stands in for real terminal enrollment (say so in a comment). A terminal makes up its ID and asks for a token; the server issues one without questions.

- RS256 tokens, signed with an RSA key generated on first start and kept in `/keys` (a named volume). Key ID `pos-api-1`.
- Claims: `sub` = terminal ID, `store_id` (lowercase, dashed), `iss` = `aud` = `pos-api`, expiry 1 hour.
- `GET /.well-known/jwks.json` (anonymous) publishes the public key. **(for later)** PowerSync checks the API's own tokens against it, so auth doesn't change.
- Every other route except the token route needs `Authorization: Bearer <token>`, else `401`.

### API

| Method & path | Request | Response |
|---|---|---|
| `POST /api/auth/token` | `{ "terminal_id": "…" }` | `200 { "token", "expires_at", "store_id" }`. `400` if `terminal_id` is missing or over 64 characters |
| `GET /.well-known/jwks.json` | | `200` JWKS |
| `GET /api/products` | | `200 [{ id, sku, name, price }]`, active products by name |
| `GET /api/sales` | | `200 [{ id, terminal_id, sold_at, total, kind, original_sale_id, items, refunded }]`: the store's 20 most recent sales and refunds, newest first (one aggregation with two `$lookup`s). `items` = sum of line quantities |
| `POST /api/sales` | `{ "kind": "sale" \| "refund", "total", "original_sale_id", "lines": [{ product_id, qty, unit_price }] }` | `201 { "id" }`. Rules below |

IDs go out as dashed lowercase strings, money as JSON numbers, `sold_at` as ISO-8601 UTC with milliseconds. Money comes in as a JSON number or string; the API parses it with `Decimal128.fromString(String(v))`.

`POST /api/sales`:

1. The ID from the driver (`new UUID()`), the store and terminal from the token, `sold_at` from the server's UTC clock.
2. **A sale is always accepted.** The money has changed hands.
3. **A refund** must name a sale in the same store (`404 "Sale not found."`). If that sale already has a refund: `409 { "error": "This sale was already refunded." }`. A refund has no lines.
4. Insert the sale and its lines in one transaction (`session.withTransaction`), and return `201`.

**The lock is the unique partial index**, not a row lock (the shared spec allows "the database's equivalent"): two refunds of the same sale can't both commit; the second gets duplicate key error 11000 on `original_sale_id`, which the API turns into the `409`. There's no "already refunded?" read before the insert, so there's no race to lose.

The refund rule must survive both branches. It's the article's example of a business rule that stays on the server.

**Acceptance criteria**

```bash
API=localhost:8081
TOKEN=$(curl -s $API/api/auth/token -H 'content-type: application/json' -d '{"terminal_id":"t1"}' | jq -r .token)
AUTH="Authorization: Bearer $TOKEN"
curl -s -o /dev/null -w '%{http_code}\n' $API/api/products                         # 401
curl -s $API/.well-known/jwks.json | jq -r '.keys[0].kid'                           # pos-api-1
curl -s $API/api/products -H "$AUTH" | jq length                                    # 8
P=$(curl -s $API/api/products -H "$AUTH" | jq -r '.[0].id')
SALE=$(curl -s $API/api/sales -H "$AUTH" -H 'content-type: application/json' \
  -d "{\"kind\":\"sale\",\"total\":9.0,\"lines\":[{\"product_id\":\"$P\",\"qty\":2,\"unit_price\":4.5}]}" | jq -r .id)
curl -s $API/api/sales -H "$AUTH" | jq '.[0] | {items, total, refunded}'           # 2, 9, false
refund() { curl -s -o /dev/null -w '%{http_code}\n' $API/api/sales -H "$AUTH" -H 'content-type: application/json' \
  -d "{\"kind\":\"refund\",\"total\":9.0,\"original_sale_id\":\"$SALE\",\"lines\":[]}"; }
refund                                                                               # 201
refund                                                                               # 409
```

- The token header has `"alg":"RS256","kid":"pos-api-1"`; the payload has `sub`, `store_id`, `aud` = `pos-api`.
- Restarting the server keeps the key: old tokens still work.
- Five concurrent refunds of one sale: one `201`, four `409`, one refund document.
- In `mongosh`, a stored sale has `_id`, `store_id` and line IDs of type `binData` (UUID), `total` of type `decimal`, `sold_at` of type `date`.

## 3. App (`app/`)

Flutter 3.50 (Dart 3.14), Material from the `material_ui` package (Flutter 3.47+ deprecates `package:flutter/material.dart`), `http`, `shared_preferences`. `StatefulWidget` + `setState`, no state library. One screen. No local database and no caching: the screen shows what the API last returned. Package `com.example.pos`.

- `apiUrl = 'http://10.0.2.2:8081'` (the emulator's address for the host). Cleartext HTTP is allowed for `10.0.2.2` only, by a debug-only network security config (`android/app/src/debug/`). The main manifest declares `INTERNET` (Flutter's template only puts it in the debug and profile manifests).
- **Identity:** on first launch, make up a terminal ID (`terminal-` + 4 hex characters), keep it in `shared_preferences`. Fetch a token on first use, keep it in memory, and on `401` fetch a new one and retry once. Keep every API call in one class, `Api` (`lib/api.dart`). **(for later)** The upload code calls it.

### The screen

- **Header:** "Register", the terminal ID, and a **Refresh** button.
- **Banner** (dismissable): errors, see below.
- **Catalog:** each active product with its price. Tapping one adds it to the cart.
- **Cart:** the lines, the total, **Charge $X** and **Clear**. Charge records the sale with each line's current price.
- **Recent sales:** the store's sales and refunds from every terminal: time, terminal, item count and total. A sale that isn't refunded has a **Refund** button.
- Loads on start, after each write, and on Refresh. **No polling**: a back-office price change only shows after Refresh. That's the baseline's pain point, so don't fix it.
- Test IDs with `Semantics(identifier: …)`, which Android exposes as the node's `resource-id` in `uiautomator dump`: `product-<sku>`, `cart`, `charge`, `clear`, `refresh`, `sale-<first 8 of id>`, `refund-<first 8 of id>`, `banner`.

### Errors and offline (deliberate baseline behavior)

- No network, a timeout or a 5xx: banner *"Couldn't reach the server. Check your connection and try again."* **Keep the cart**, so the cashier can press Charge again. Nothing is queued or retried.
- A 4xx: the banner shows the server's `error` text (e.g. *"This sale was already refunded."*), then the screen reloads.
- With the server stopped, launching the app shows the banner and an empty catalog.

**Acceptance criteria** (emulator, stack running; `flutter build apk --debug`, `adb install -r build/app/outputs/flutter-apk/app-debug.apk`)
- First launch shows 8 products and the terminal ID.
- Add 2 Lattes and a Croissant, Charge: the cart clears and the sale shows at the top of Recent sales with 3 items.
- Refund it: it shows as refunded, with the refund above it.
- Change a price in `mongosh`: the app shows the old price until Refresh.
- Two emulators: a sale on one shows on the other after Refresh. Refunding the same sale on both: the second gets the 409 banner.
- Stop the server, Charge: the banner appears and the cart stays. Start it, Charge again: it works.

## 4. README.md

Short: prerequisites (Docker, Flutter 3.38+, the Android SDK and an emulator), `cp .env.template .env`, `docker compose up -d --build`, build and install the app, back-office `mongosh` examples.

## Out of scope (deliberately)

- Offline support of any kind: local database, cache, outbox, retries, polling.
- Client-generated IDs and device timestamps.
- Real enrollment and sign-in, more than one store, a stores collection, staff accounts, tax, discounts, payments, receipts, partial refunds.
- An admin UI. `mongosh` is the back office.
- Tests, CI, production configuration (HTTPS, secrets, key rotation).
- Any MongoDB feature beyond plain collections, validators and indexes (change-stream settings come with PowerSync).
