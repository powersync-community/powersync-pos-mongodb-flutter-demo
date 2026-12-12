import 'package:material_ui/material_ui.dart';

import 'api.dart';

const couldNotReach = "Couldn't reach the server. Check your connection and try again.";

class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key, required this.api});
  final Api api;

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  List<Product> products = [];
  List<Sale> sales = [];
  final cart = <Product>[];
  String? banner;

  Api get api => widget.api;

  @override
  void initState() {
    super.initState();
    load();
  }

  /// Loads the catalog and recent sales from the API. No cache: on error, the screen keeps what it had.
  Future<void> load() async {
    try {
      final p = await api.products();
      final s = await api.sales();
      setState(() {
        products = p;
        sales = s;
      });
    } catch (e) {
      showError(e);
    }
  }

  /// A 4xx shows the API's error text; anything else means the request didn't get through.
  void showError(Object e) => setState(() => banner = e is ApiException && e.status < 500 ? e.message : couldNotReach);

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

  Future<void> charge() async {
    setState(() => banner = null);
    final items = [...cart];
    try {
      await api.postSale({
        'kind': 'sale',
        'total': total(items),
        'original_sale_id': null,
        'lines': [
          for (final (p, qty) in grouped(items)) {'product_id': p.id, 'qty': qty, 'unit_price': p.price},
        ],
      });
      setState(cart.clear);
    } catch (e) {
      showError(e); // The cart stays, so the cashier can press Charge again.
      if (!(e is ApiException && e.status < 500)) return;
    }
    await load();
  }

  Future<void> refund(Sale sale) async {
    setState(() => banner = null);
    try {
      await api.postSale({'kind': 'refund', 'total': sale.total, 'original_sale_id': sale.id, 'lines': []});
    } catch (e) {
      showError(e);
      if (!(e is ApiException && e.status < 500)) return;
    }
    await load();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Register'),
            Text(api.terminalId, style: t.bodySmall),
          ],
        ),
        actions: [
          Semantics(
            identifier: 'refresh',
            child: TextButton(
              onPressed: () {
                setState(() => banner = null);
                load();
              },
              child: const Text('Refresh'),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          if (banner != null) ErrorBanner(text: banner!, onDismiss: () => setState(() => banner = null)),
          Text('Catalog', style: t.titleMedium),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final p in products)
                Semantics(
                  identifier: 'product-${p.sku}',
                  child: OutlinedButton(
                    onPressed: () => setState(() => cart.add(p)),
                    child: Text('${p.name} ${money(p.price)}'),
                  ),
                ),
            ],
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
          for (final s in sales) SaleRow(sale: s, onRefund: () => refund(s)),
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
