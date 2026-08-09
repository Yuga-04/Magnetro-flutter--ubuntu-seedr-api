import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class Storage {
  static const _store = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  static const _tokenKey = 'seedr_api_token';

  static Future<void> saveApiToken(String token) async {
    await _store.write(key: _tokenKey, value: token);
  }

  static Future<String?> getApiToken() async {
    return _store.read(key: _tokenKey);
  }

  static Future<void> clearApiToken() async {
    await _store.delete(key: _tokenKey);
  }
}