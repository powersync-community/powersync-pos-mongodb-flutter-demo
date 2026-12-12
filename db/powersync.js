// What PowerSync needs from MongoDB: the DBA's checklist. Run once, as an admin, after db/init.js.
// (mongo-rs-init runs it on an empty database; on an existing one: mongosh … db/powersync.js)
const pos = db.getSiblingDB('pos');

// Post-images on every collection the sync streams read (the Service runs with post_images: read_only).
for (const c of ['products', 'sales', 'sale_lines']) {
  pos.runCommand({ collMod: c, changeStreamPreAndPostImages: { enabled: true } });
}

// The replication user: read and watch `pos`, and manage the Service's own _powersync_checkpoints collection.
pos.createRole({
  role: 'powersync',
  privileges: [
    { resource: { db: 'pos', collection: '' }, actions: ['listCollections', 'find', 'changeStream'] },
    {
      resource: { db: 'pos', collection: '_powersync_checkpoints' },
      actions: ['createCollection', 'dropCollection', 'find', 'changeStream', 'insert', 'update', 'remove'],
    },
  ],
  roles: [],
});
pos.createUser({ user: 'powersync', pwd: 'powersync', roles: ['powersync'] }); // local development password

// Bucket storage for a self-hosted Service: same replica set, its own database.
db.getSiblingDB('powersync_storage').createUser({
  user: 'powersync_storage',
  pwd: 'powersync', // local development password
  roles: ['readWrite', 'dbAdmin'],
});
