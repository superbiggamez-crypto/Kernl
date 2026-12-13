import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Secure storage for sensitive data using platform keychain.
///
/// Uses flutter_secure_storage which maps to Keychain on iOS.
/// Use this for sensitive data like SoundCloud client secrets,
/// OAuth tokens, or pairing tokens.
class SecureStorage {
  SecureStorage._();
  static final SecureStorage instance = SecureStorage._();

  final _storage = const FlutterSecureStorage();

  /// Read a value from secure storage.
  Future<String?> read(String key) async {
    return await _storage.read(key: key);
  }

  /// Write a value to secure storage.
  Future<void> write(String key, String value) async {
    await _storage.write(key: key, value: value);
  }

  /// Delete a value from secure storage.
  Future<void> delete(String key) async {
    await _storage.delete(key: key);
  }

  /// Read all keys from secure storage.
  Future<Map<String, String>> readAll() async {
    return await _storage.readAll();
  }

  /// Delete all values from secure storage.
  Future<void> deleteAll() async {
    await _storage.deleteAll();
  }
}

/// Legacy getter for compatibility.
Future<String?> secureRead(String key) async {
  return SecureStorage.instance.read(key);
}

/// Legacy getter for compatibility.
Future<void> secureWrite(String key, String value) async {
  await SecureStorage.instance.write(key, value);
}

/// Legacy getter for compatibility.
Future<void> secureDelete(String key) async {
  await SecureStorage.instance.delete(key);
}
