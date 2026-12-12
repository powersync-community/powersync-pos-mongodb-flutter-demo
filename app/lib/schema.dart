import 'package:powersync/powersync.dart';

/// The PowerSync Service as the emulator sees this computer.
const powerSyncUrl = 'http://10.0.2.2:8090';

/// Only the columns the app reads. `id` is implicit. Money syncs as text and is read as `real`.
// Production: keep money as text (or integer cents) and do the arithmetic in a decimal type.
const schema = Schema([
  Table('products', [Column.text('sku'), Column.text('name'), Column.real('price')]),
  Table('sales', [
    Column.text('terminal_id'),
    Column.text('sold_at'),
    Column.real('total'),
    Column.text('kind'),
    Column.text('original_sale_id'),
  ]),
  Table('sale_lines', [
    Column.text('sale_id'),
    Column.text('product_id'),
    Column.integer('qty'),
    Column.real('unit_price'),
  ]),
]);
