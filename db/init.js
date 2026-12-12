// The app's database: collections, validators, indexes, seed data, and the API's user.
// mongo-rs-init runs it once, on an empty `pos` database.
const pos = db.getSiblingDB('pos');

pos.createCollection('products', {
  validator: {
    $jsonSchema: {
      required: ['_id', 'sku', 'name', 'price', 'active'],
      properties: {
        _id: { bsonType: 'binData' }, // UUID
        sku: { bsonType: 'string', maxLength: 32 },
        name: { bsonType: 'string', maxLength: 200 },
        price: { bsonType: 'decimal' },
        active: { bsonType: 'bool' },
      },
    },
  },
});
pos.products.createIndex({ sku: 1 }, { unique: true });

pos.createCollection('sales', {
  validator: {
    $jsonSchema: {
      required: ['_id', 'store_id', 'terminal_id', 'sold_at', 'total', 'kind', 'original_sale_id'],
      properties: {
        _id: { bsonType: 'binData' },
        store_id: { bsonType: 'binData' },
        terminal_id: { bsonType: 'string', maxLength: 64 },
        sold_at: { bsonType: 'date' }, // UTC
        total: { bsonType: 'decimal' },
        kind: { enum: ['sale', 'refund'] },
        original_sale_id: { bsonType: ['binData', 'null'] }, // the sale a refund refunds
      },
    },
  },
});
pos.sales.createIndex({ store_id: 1, sold_at: -1 });
// A sale can be refunded once: a second refund of the same sale is a duplicate key.
pos.sales.createIndex({ original_sale_id: 1 }, { unique: true, partialFilterExpression: { kind: 'refund' } });

pos.createCollection('sale_lines', {
  validator: {
    $jsonSchema: {
      required: ['_id', 'sale_id', 'store_id', 'product_id', 'qty', 'unit_price'],
      properties: {
        _id: { bsonType: 'binData' },
        sale_id: { bsonType: 'binData' },
        store_id: { bsonType: 'binData' },
        product_id: { bsonType: 'binData' },
        qty: { bsonType: 'int' },
        unit_price: { bsonType: 'decimal' }, // the price at sale time
      },
    },
  },
});
pos.sale_lines.createIndex({ sale_id: 1 });

// A coffee counter. One store, 11111111-1111-4111-8111-111111111111, set by the API (no stores collection).
pos.products.insertMany([
  ['LATTE', 'Latte', '4.50'],
  ['CAPP', 'Cappuccino', '4.25'],
  ['ESP', 'Espresso', '3.00'],
  ['DRIP', 'Drip coffee', '2.75'],
  ['CROIS', 'Croissant', '3.50'],
  ['MUFFIN', 'Blueberry muffin', '3.25'],
  ['BAGEL', 'Bagel', '2.95'],
  ['OJ', 'Orange juice', '3.95'],
].map(([sku, name, price]) => ({ _id: UUID(), sku, name, price: Decimal128(price), active: true })));

// The API's own user. Its password comes from .env.
pos.createUser({ user: 'pos_api', pwd: process.env.POS_API_PASSWORD, roles: [{ role: 'readWrite', db: 'pos' }] });
