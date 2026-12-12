# POS Example: MongoDB + Node.js/Express (TypeScript) + Flutter

The companion repo for the PowerSync guide *Migrating a MongoDB and Flutter Point of Sale App to Offline-First*. A coffee-counter point-of-sale app: a terminal shows the catalog, builds a cart, records sales and refunds, and lists the store's recent sales from every terminal.

| Branch | State |
|---|---|
| `main` | The starting point: an **online-only** REST app. MongoDB 8.0, an Express API in TypeScript, a Flutter app that calls the API for every read and write. See [SPEC.md](SPEC.md). |
| `powersync-backend` | Adds the PowerSync Service: MongoDB post-images and a replication user (`db/powersync.js`), Sync Streams, the API's JWKS for auth, and an idempotent `POST /api/sales`. See [SPEC_POWERSYNC_EXISTING_API.md](SPEC_POWERSYNC_EXISTING_API.md). |
| `powersync-flutter` | Makes the app offline-first: the PowerSync Dart SDK, local reads, writes through the upload queue, a sync status line, and a banner for rejected writes. |

## Prerequisites

- Docker
- Flutter 3.38 or later, the Android SDK and an emulator. The app talks to `10.0.2.2`, the emulator's address for this computer.

## Run it

```bash
cp .env.template .env               # local-development passwords; edit if you like
docker compose up -d --build        # MongoDB, the API (:8081), PowerSync (:8090)
cd app && flutter run               # with an emulator running
```

| Container | What it does |
|---|---|
| `mongo` | MongoDB 8.0, a single-node replica set with access control on |
| `mongo-rs-init` | One-shot: starts the replica set and, on an empty database, runs `db/init.js` (collections, indexes, seed, the API's user) and `db/powersync.js` (post-images, the `powersync` and `powersync_storage` users) |
| `server` | The API on http://localhost:8081. It signs its tokens with a key it generates on first start, and publishes the public key at `/.well-known/jwks.json` |
| `powersync` | The PowerSync Service on http://localhost:8090. It replicates `pos` through change streams (`powersync/sync-config.yaml` says what each terminal gets), keeps its buckets in the `powersync_storage` database, and checks the API's tokens against the API's JWKS |

To check PowerSync is replicating: `docker compose logs powersync | grep 'Activated new replication stream'`.

Switching from `main` with an existing volume: `docker compose down -v` first, so `db/powersync.js` runs (or run it by hand: `docker compose exec -T mongo sh -c 'mongosh -u root -p "$MONGO_INITDB_ROOT_PASSWORD" --authenticationDatabase admin' < db/powersync.js`).

The app makes up a terminal ID on first launch. Every terminal is in the same store.

The app reads and writes a local SQLite database that PowerSync keeps in sync, so it works offline: sales and refunds rung up without a network upload through the same `POST /api/sales` when it's back. A line under the title says when it's offline or has changes waiting, and a banner shows a write the API refused (a refund of a sale that another terminal already refunded).

## The back office

There's no admin UI. Change the catalog with `mongosh`, as root (the password is in `.env`):

```bash
mdb() { docker compose exec mongo sh -c 'mongosh -u root -p "$MONGO_INITDB_ROOT_PASSWORD" --authenticationDatabase admin pos --quiet --eval "$1"' sh "$1"; }
mdb 'db.products.updateOne({ sku: "LATTE" }, { $set: { price: Decimal128("4.75") } })'
mdb 'db.products.updateOne({ sku: "BAGEL" }, { $set: { active: false } })'
```

On `main`, the app shows these after **Refresh**. With PowerSync, they reach the terminals in well under a second (0.11–0.16 s from the update to the display, measured on an emulator).

To start over with an empty database: `docker compose down -v`.
