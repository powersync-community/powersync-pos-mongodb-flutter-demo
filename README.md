# POS Example: MongoDB + Node.js/Express (TypeScript) + Flutter

The companion repo for the PowerSync guide *Migrating a MongoDB and Flutter Point of Sale App to Offline-First*. A coffee-counter point-of-sale app: a terminal shows the catalog, builds a cart, records sales and refunds, and lists the store's recent sales from every terminal.

| Branch | State |
|---|---|
| `main` | The starting point: an **online-only** REST app. MongoDB 8.0, an Express API in TypeScript, a Flutter app that calls the API for every read and write. See [SPEC.md](SPEC.md). |

## Prerequisites

- Docker
- Flutter 3.38 or later, the Android SDK and an emulator. The app talks to `10.0.2.2`, the emulator's address for this computer.

## Run it

```bash
cp .env.template .env               # local-development passwords; edit if you like
docker compose up -d --build        # MongoDB and the API
cd app && flutter run               # with an emulator running
```

| Container | What it does |
|---|---|
| `mongo` | MongoDB 8.0, a single-node replica set with access control on |
| `mongo-rs-init` | One-shot: starts the replica set and, on an empty database, runs `db/init.js` (collections, indexes, seed, the API's user) |
| `server` | The API on http://localhost:8081. It signs its tokens with a key it generates on first start, and publishes the public key at `/.well-known/jwks.json` |

The app makes up a terminal ID on first launch. Every terminal is in the same store.

## The back office

There's no admin UI. Change the catalog with `mongosh`, as root (the password is in `.env`):

```bash
mdb() { docker compose exec mongo sh -c 'mongosh -u root -p "$MONGO_INITDB_ROOT_PASSWORD" --authenticationDatabase admin pos --quiet --eval "$1"' sh "$1"; }
mdb 'db.products.updateOne({ sku: "LATTE" }, { $set: { price: Decimal128("4.75") } })'
mdb 'db.products.updateOne({ sku: "BAGEL" }, { $set: { active: false } })'
```

The app shows these after **Refresh**.

To start over with an empty database: `docker compose down -v`.
