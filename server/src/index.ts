import express, { type ErrorRequestHandler } from 'express';
import { Decimal128, MongoClient, MongoServerError, UUID } from 'mongodb';
import { auth, requireAuth, type Auth } from './auth.js';

interface Product { _id: UUID; sku: string; name: string; price: Decimal128; active: boolean }
interface Sale {
  _id: UUID; store_id: UUID; terminal_id: string; sold_at: Date; total: Decimal128;
  kind: 'sale' | 'refund'; original_sale_id: UUID | null;
}
interface SaleLine { _id: UUID; sale_id: UUID; store_id: UUID; product_id: UUID; qty: number; unit_price: Decimal128 }

const client = new MongoClient(process.env.MONGODB_URI ?? 'mongodb://localhost:27017/pos');
const db = client.db();
const products = db.collection<Product>('products');
const sales = db.collection<Sale>('sales');
const saleLines = db.collection<SaleLine>('sale_lines');

const app = express();
app.use(express.json());
app.use((req, res, next) => {
  res.on('finish', () => console.log(`${req.method} ${req.originalUrl} ${res.statusCode}`));
  next();
});
app.use(auth);

app.get('/api/products', requireAuth, async (_req, res) => {
  const rows = await products.find({ active: true }).sort({ name: 1 }).toArray();
  res.json(rows.map((p) => ({ id: p._id.toHexString(), sku: p.sku, name: p.name, price: Number(p.price.toString()) })));
});

app.get('/api/sales', requireAuth, async (_req, res) => {
  const { storeId } = res.locals.auth as Auth;
  const rows = await sales.aggregate([
    { $match: { store_id: new UUID(storeId) } },
    { $sort: { sold_at: -1 } },
    { $limit: 20 },
    { $lookup: { from: 'sale_lines', localField: '_id', foreignField: 'sale_id', as: 'lines' } },
    { $lookup: { from: 'sales', localField: '_id', foreignField: 'original_sale_id', pipeline: [{ $match: { kind: 'refund' } }], as: 'refunds' } },
    { $addFields: { items: { $sum: '$lines.qty' }, refunded: { $gt: [{ $size: '$refunds' }, 0] } } },
  ]).toArray();
  res.json(rows.map((s) => ({
    id: s._id.toHexString(),
    terminal_id: s.terminal_id,
    sold_at: s.sold_at.toISOString(),
    total: Number(s.total.toString()),
    kind: s.kind,
    original_sale_id: s.original_sale_id?.toHexString() ?? null,
    items: s.items,
    refunded: s.refunded,
  })));
});

// Safe to repeat: the device sends its own IDs and retries until it gets an answer.
app.post('/api/sales', requireAuth, async (req, res) => {
  const { id, sold_at, kind, total, original_sale_id, lines = [] } = req.body;
  const { terminalId, storeId } = res.locals.auth as Auth;
  const store = new UUID(storeId);
  const saleId = id ? new UUID(id) : new UUID(); // Older app versions send no ID.
  // Production: validate the request (kind, lines, quantities, and a refund's total against the sale).
  // A repeat of a sale that's already stored gets 200 before any business rule runs.
  // Production: if the existing sale belongs to another store or terminal, return 400 instead.
  if (id && (await sales.findOne({ _id: saleId }, { projection: { _id: 1 } }))) {
    res.json({ id: saleId.toHexString() });
    return;
  }
  if (kind === 'refund' && !(UUID.isValid(original_sale_id ?? '') &&
      (await sales.findOne({ _id: new UUID(original_sale_id), store_id: store, kind: 'sale' })))) {
    res.status(404).json({ error: 'Sale not found.' });
    return;
  }
  try {
    // The sale and its lines in one transaction.
    await client.withSession((session) => session.withTransaction(async () => {
      await sales.insertOne({
        _id: saleId, store_id: store, terminal_id: terminalId,
        sold_at: sold_at ? new Date(sold_at) : new Date(), // Production: check sold_at against a wrong device clock.
        total: Decimal128.fromString(String(total)), kind,
        original_sale_id: kind === 'refund' ? new UUID(original_sale_id) : null,
      }, { session });
      if (lines.length) {
        await saleLines.insertMany(lines.map((l: { id?: string; product_id: string; qty: number; unit_price: number | string }) => ({
          _id: l.id ? new UUID(l.id) : new UUID(), sale_id: saleId, store_id: store, product_id: new UUID(l.product_id),
          qty: l.qty, unit_price: Decimal128.fromString(String(l.unit_price)),
        })), { session });
      }
    }));
  } catch (e) {
    if (!(e instanceof MongoServerError) || e.code !== 11000) throw e;
    // A concurrent copy of this request committed first.
    if (await sales.findOne({ _id: saleId }, { projection: { _id: 1 } })) {
      res.json({ id: saleId.toHexString() });
      return;
    }
    // The unique index on refunds: this sale already has one.
    if (e.keyPattern?.original_sale_id) {
      res.status(409).json({ error: 'This sale was already refunded.' });
      return;
    }
    throw e;
  }
  res.status(201).json({ id: saleId.toHexString() });
});

const onError: ErrorRequestHandler = (err, _req, res, _next) => {
  if (err.status && err.status < 500) { // e.g. a malformed JSON body
    res.status(err.status).json({ error: err.message });
    return;
  }
  console.error(err);
  res.status(500).json({ error: 'Something went wrong.' });
};
app.use(onError);

await client.connect();
app.listen(8081, () => console.log('POS API listening on :8081'));
