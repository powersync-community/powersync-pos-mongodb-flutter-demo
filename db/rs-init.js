// Run by the mongo-rs-init container (as root) on every `docker compose up`.
// Starts the single-node replica set once, waits for a primary, then sets up an empty `pos` database.
try {
  rs.status();
} catch {
  rs.initiate({ _id: 'rs0', members: [{ _id: 0, host: 'mongo:27017' }] });
}
while (!db.hello().isWritablePrimary) sleep(500);

if (db.getSiblingDB('pos').getCollectionNames().length === 0) {
  load('/db/init.js');
  load('/db/powersync.js');
}
