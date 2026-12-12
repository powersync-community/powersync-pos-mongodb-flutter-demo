import 'package:material_ui/material_ui.dart';
import 'package:powersync/powersync.dart' hide Column;

import 'sync.dart';

class Product {
  Product.fromRow(Map<String, dynamic> r) : id = r['id'], sku = r['sku'], name = r['name'], price = r['price'];
  final String id;
  final String sku;
  final String name;
  final double price;
}

class Sale {
  Sale.fromRow(Map<String, dynamic> r)
    : id = r['id'],
      terminalId = r['terminal_id'] ?? '',
      soldAt = DateTime.parse(r['sold_at']),
      total = r['total'],
      kind = r['kind'],
      items = r['items'],
      refunded = r['refunded'] == 1;
  final String id;
  final String terminalId;
  final DateTime soldAt;
  final double total;
  final String kind;
  final int items;
  final bool refunded;
}

/// The same shape as the API's `GET /api/sales`: the 20 most recent sales and refunds.
const recentSalesSql = '''
SELECT s.id, s.terminal_id, s.sold_at, s.total, s.kind, s.original_sale_id,
       (SELECT COALESCE(SUM(l.qty), 0) FROM sale_lines l WHERE l.sale_id = s.id) AS items,
       EXISTS (SELECT 1 FROM sales r WHERE r.original_sale_id = s.id) AS refunded
FROM sales s ORDER BY s.sold_at DESC LIMIT 20
''';

class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key, required this.db, required this.terminalId, required this.uploader});
  final PowerSyncDatabase db;
  final String terminalId;
  final SaleUploader uploader;

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final cart = <Product>[];
  // Created once, not in build(), so a rebuild doesn't re-subscribe.
  late final Stream<List<Product>> products;
  late final Stream<List<Sale>> sales;
  late final Stream<bool> pending;

  PowerSyncDatabase get db => widget.db;

  @override
  void initState() {
    super.initState();
    products = db
        .watch('SELECT id, sku, name, price FROM products ORDER BY name')
        .map((rows) => rows.map(Product.fromRow).toList());
    sales = db.watch(recentSalesSql).map((rows) => rows.map(Sale.fromRow).toList());
    pending = db.watch('SELECT EXISTS(SELECT 1 FROM ps_crud) AS pending').map((rows) => rows.first['pending'] == 1);
  }

  /// The sum of the lines that get stored (each line's current price × qty), rounded to cents.
  double total(List<Product> items) =>
      (grouped(items).fold(0.0, (sum, line) => sum + line.$1.price * line.$2) * 100).round() / 100;

  /// Each product with its quantity, in the order first added.
  List<(Product, int)> grouped(List<Product> items) {
    final qty = <String, (Product, int)>{};
    for (final p in items) {
      qty[p.id] = (p, (qty[p.id]?.$2 ?? 0) + 1);
    }
    return qty.values.toList();
  }

  /// Records the sale locally, in one transaction. PowerSync uploads it when it can.
  Future<void> charge() async {
    final items = [...cart];
    await db.writeTransaction((tx) async {
      final saleId = (await tx.get('SELECT uuid() AS id'))['id'] as String;
      await tx.execute(
        "INSERT INTO sales (id, terminal_id, sold_at, total, kind) "
        "VALUES (?, ?, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'), ?, 'sale')",
        [saleId, widget.terminalId, total(items)],
      );
      for (final (product, qty) in grouped(items)) {
        await tx.execute(
          'INSERT INTO sale_lines (id, sale_id, product_id, qty, unit_price) VALUES (uuid(), ?, ?, ?, ?)',
          [saleId, product.id, qty, product.price],
        );
      }
    });
    setState(cart.clear);
  }

  Future<void> refund(Sale sale) => db.execute(
    "INSERT INTO sales (id, terminal_id, sold_at, total, kind, original_sale_id) "
    "VALUES (uuid(), ?, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'), ?, 'refund', ?)",
    [widget.terminalId, sale.total, sale.id],
  );

  /// "Offline." / "Offline. Changes pending." / "Changes pending." (connected, but uploads failing), or nothing.
  Widget statusLine(TextStyle? style) => StreamBuilder<SyncStatus>(
    stream: db.statusStream,
    initialData: db.currentStatus,
    builder: (context, status) => StreamBuilder<bool>(
      stream: pending,
      builder: (context, pending) {
        final connected = status.data?.connected ?? false;
        final hasPending = pending.data ?? false;
        final text = !connected
            ? (hasPending ? 'Offline. Changes pending.' : 'Offline.')
            : (hasPending ? 'Changes pending.' : null);
        if (text == null) return const SizedBox.shrink();
        return Semantics(
          identifier: 'sync_status',
          child: Text(text, style: style),
        );
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 72,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Register'),
            Text(widget.terminalId, style: t.bodySmall),
            statusLine(t.bodySmall),
          ],
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          ValueListenableBuilder(
            valueListenable: widget.uploader.rejection,
            builder: (context, rejection, _) => rejection == null
                ? const SizedBox.shrink()
                : ErrorBanner(text: rejection, onDismiss: () => widget.uploader.rejection.value = null),
          ),
          Text('Catalog', style: t.titleMedium),
          StreamBuilder(
            stream: products,
            builder: (context, snapshot) => Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final p in snapshot.data ?? <Product>[])
                  Semantics(
                    identifier: 'product-${p.sku}',
                    child: OutlinedButton(
                      onPressed: () => setState(() => cart.add(p)),
                      child: Text('${p.name} ${money(p.price)}'),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Semantics(
            identifier: 'cart',
            container: true,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Cart', style: t.titleMedium),
                    if (cart.isEmpty) const Text('Tap a product to add it.'),
                    for (final (p, qty) in grouped(cart)) Text('$qty × ${p.name}  ${money(p.price * qty)}'),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Semantics(
                            identifier: 'charge',
                            child: FilledButton(
                              onPressed: cart.isEmpty ? null : charge,
                              child: Text('Charge ${money(total(cart))}'),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Semantics(
                          identifier: 'clear',
                          child: OutlinedButton(
                            onPressed: cart.isEmpty ? null : () => setState(cart.clear),
                            child: const Text('Clear'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text('Recent sales', style: t.titleMedium),
          StreamBuilder(
            stream: sales,
            builder: (context, snapshot) => Column(
              children: [for (final s in snapshot.data ?? <Sale>[]) SaleRow(sale: s, onRefund: () => refund(s))],
            ),
          ),
        ],
      ),
    );
  }
}

String money(double v) => '\$${v.toStringAsFixed(2)}';

String time(DateTime t) {
  final l = t.toLocal();
  return [l.hour, l.minute, l.second].map((n) => n.toString().padLeft(2, '0')).join(':');
}

class SaleRow extends StatelessWidget {
  const SaleRow({super.key, required this.sale, required this.onRefund});
  final Sale sale;
  final VoidCallback onRefund;

  @override
  Widget build(BuildContext context) {
    final short = sale.id.substring(0, 8);
    final refund = sale.kind == 'refund';
    return Semantics(
      identifier: 'sale-$short',
      container: true,
      child: ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(
          refund
              ? 'Refund  -${money(sale.total)}'
              : '${sale.items} ${sale.items == 1 ? 'item' : 'items'}  ${money(sale.total)}',
        ),
        subtitle: Text('${time(sale.soldAt)}  ${sale.terminalId}'),
        trailing: refund
            ? null
            : sale.refunded
            ? const Text('Refunded')
            : Semantics(
                identifier: 'refund-$short',
                child: OutlinedButton(onPressed: onRefund, child: const Text('Refund')),
              ),
      ),
    );
  }
}

class ErrorBanner extends StatelessWidget {
  const ErrorBanner({super.key, required this.text, required this.onDismiss});
  final String text;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Semantics(
      identifier: 'banner',
      container: true,
      child: Card(
        color: c.errorContainer,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(text, style: TextStyle(color: c.onErrorContainer)),
              ),
              TextButton(onPressed: onDismiss, child: const Text('Dismiss')),
            ],
          ),
        ),
      ),
    );
  }
}
