import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'register_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final api = await Api.create();
  runApp(
    MaterialApp(
      title: 'Register',
      theme: ThemeData(colorSchemeSeed: Colors.brown),
      home: RegisterScreen(api: api),
    ),
  );
}
