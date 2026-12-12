import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:powersync/powersync.dart';

import 'api.dart';
import 'register_screen.dart';
import 'schema.dart';
import 'sync.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final api = await Api.create();
  final uploader = SaleUploader(api);

  final dir = await getApplicationSupportDirectory();
  final db = PowerSyncDatabase(schema: schema, path: join(dir.path, 'pos.db'));
  await db.initialize();
  // Works offline too. The SDK keeps retrying in the background, so don't wait for it.
  // Production: on a fresh install with no network, the catalog is empty until the first sync.
  // Await db.waitForFirstSync(), or show a syncing state until db.currentStatus.hasSynced is true.
  db.connect(
    connector: ConnectRequest(
      endpoint: powerSyncUrl,
      authenticator: ApiAuthenticator(api),
      uploader: MutationUploader(uploader.upload),
    ),
  );

  runApp(
    MaterialApp(
      title: 'Register',
      theme: ThemeData(colorSchemeSeed: Colors.brown),
      home: RegisterScreen(db: db, terminalId: api.terminalId, uploader: uploader),
    ),
  );
}
