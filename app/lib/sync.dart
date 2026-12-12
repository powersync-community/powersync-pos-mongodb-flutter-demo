import 'package:flutter/foundation.dart';
import 'package:powersync/powersync.dart';

import 'api.dart';

/// Gives PowerSync the API's own token. The PowerSync Service checks it against the API's JWKS.
class ApiAuthenticator implements Authenticator {
  ApiAuthenticator(this.api);
  final Api api;

  /// Cached in `Api`; calls the API on first use and after `invalidateCredentials()`.
  @override
  Future<String> resolveCredentials(Future<void> abortSignal) => api.token();

  /// The SDK calls this when the token is about to expire, or the PowerSync Service rejected it.
  @override
  void invalidateCredentials() => api.clearToken();
}

/// Uploads each local transaction (a sale or refund, plus its lines) through the existing `POST /api/sales`.
class SaleUploader {
  SaleUploader(this.api);
  final Api api;

  /// The latest rejected write. The screen shows it as a banner.
  // Production: this is lost on restart.
  final rejection = ValueNotifier<String?>(null);

  Future<void> upload(PowerSyncDatabase db) async {
    final tx = await db.getNextCrudTransaction();
    if (tx == null) return;
    final saleEntry = tx.crud.firstWhere((e) => e.table == 'sales'); // the app only inserts sales
    final sale = saleEntry.opData!;
    try {
      await api.postSale({
        'id': saleEntry.id,
        'kind': sale['kind'],
        'sold_at': sale['sold_at'],
        'total': (sale['total'] as num).toStringAsFixed(2), // money as a string, for Decimal128
        'original_sale_id': sale['original_sale_id'],
        'lines': [
          for (final l in tx.crud.where((e) => e.table == 'sale_lines'))
            {
              'id': l.id,
              'product_id': l.opData!['product_id'],
              'qty': l.opData!['qty'],
              'unit_price': (l.opData!['unit_price'] as num).toStringAsFixed(2),
            },
        ],
      });
    } on ApiException catch (e) {
      // 401 (Api already retried with a new token) and 5xx: throw, so the SDK retries later.
      if (e.status == 401 || e.status >= 500) rethrow;
      // Any other 4xx: rejected and removed from the queue. Show it, then complete.
      // Production: keep rejected writes (a local-only table, or a dead-letter collection on the server) so none is lost silently.
      rejection.value = '${sale['kind'] == 'refund' ? 'Refund' : 'Sale'} not saved. ${e.message}';
    } // Network errors and timeouts propagate: the transaction stays queued.
    // Production: complete() also removes any entry in the transaction that wasn't sent. Send or reject each one.
    await tx.complete();
  }
}
