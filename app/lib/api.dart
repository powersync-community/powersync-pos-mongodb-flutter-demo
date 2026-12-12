import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// The API as the emulator sees this computer.
const apiUrl = 'http://10.0.2.2:8081';

/// A 4xx or 5xx from the API, with its `error` text.
class ApiException implements Exception {
  ApiException(this.status, this.message);
  final int status;
  final String message;
  @override
  String toString() => message;
}

/// Every call to the API. Network errors and timeouts propagate as they are.
class Api {
  Api._(this.terminalId);
  final String terminalId;
  String? _token;

  /// The terminal makes up its ID on first launch and keeps it.
  static Future<Api> create() async {
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString('terminal_id');
    if (id == null) {
      final r = Random.secure();
      id = 'terminal-${List.generate(4, (_) => r.nextInt(16).toRadixString(16)).join()}';
      await prefs.setString('terminal_id', id);
    }
    return Api._(id);
  }

  /// The API's token, fetched on first use and kept in memory.
  Future<String> token() async => _token ??= await _fetchToken();

  void clearToken() => _token = null;

  Future<String> _fetchToken() async {
    final res = await http
        .post(
          Uri.parse('$apiUrl/api/auth/token'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({'terminal_id': terminalId}),
        )
        .timeout(const Duration(seconds: 10));
    return _decode(res)['token'];
  }

  Future<void> postSale(Map<String, dynamic> sale) => _send('POST', '/api/sales', sale);

  /// Sends a request with the token. On 401, fetches a new token and retries once.
  Future<dynamic> _send(String method, String path, [Object? body]) async {
    for (var attempt = 0; ; attempt++) {
      final req = http.Request(method, Uri.parse('$apiUrl$path'))..headers['authorization'] = 'Bearer ${await token()}';
      if (body != null) {
        req.headers['content-type'] = 'application/json';
        req.body = jsonEncode(body);
      }
      final res = await http.Response.fromStream(await req.send().timeout(const Duration(seconds: 10)));
      if (res.statusCode == 401 && attempt == 0) {
        clearToken();
        continue;
      }
      return _decode(res);
    }
  }

  dynamic _decode(http.Response res) {
    Object? json;
    try {
      json = jsonDecode(res.body);
    } on FormatException {
      json = null; // e.g. an empty body, or a proxy's HTML error page
    }
    if (res.statusCode >= 400) {
      final error = json is Map ? json['error'] : null;
      throw ApiException(res.statusCode, error ?? res.reasonPhrase ?? 'HTTP ${res.statusCode}');
    }
    return json;
  }
}
