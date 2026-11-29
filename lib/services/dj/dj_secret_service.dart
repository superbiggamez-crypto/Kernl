import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Reads the build-time injected key through native code and stores an
/// optional user-provided override in Keychain. Keys are never written to
/// SharedPreferences, logs, crash reports, or ordinary disk storage.
class DjSecretService {
  DjSecretService({
    FlutterSecureStorage? storage,
    MethodChannel? channel,
  })  : _storage = storage ?? const FlutterSecureStorage(),
        _channel = channel ?? const MethodChannel('kernl/secrets');

  static const _customKeyName = 'kernl_dj_custom_api_key';
  static const String keyStatusBuiltIn = 'Key: built-in ✓';
  static const String keyStatusNone = 'No key';

  final FlutterSecureStorage _storage;
  final MethodChannel _channel;

  String? _builtInKey;
  String? _customKey;

  bool get hasKey => effectiveKey != null;

  String? get effectiveKey {
    if (_customKey != null && _customKey!.trim().isNotEmpty) return _customKey;
    if (_builtInKey != null && _builtInKey!.trim().isNotEmpty) return _builtInKey;
    return null;
  }

  Future<void> load() async {
    try {
      _builtInKey = await _channel.invokeMethod<String>('getNimKey');
    } on MissingPluginException catch (_) {
      _builtInKey = null;
    } catch (_) {
      _builtInKey = null;
    }
    _customKey = await _storage.read(key: _customKeyName);
  }

  Future<void> setCustomKey(String value) async {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      await clearCustomKey();
      return;
    }
    _customKey = trimmed;
    await _storage.write(key: _customKeyName, value: trimmed);
  }

  Future<void> clearCustomKey() async {
    _customKey = null;
    await _storage.delete(key: _customKeyName);
  }

  String get keyStatus {
    if (_customKey != null && _customKey!.isNotEmpty) {
      final tail = _customKey!.length > 4
          ? _customKey!.substring(_customKey!.length - 4)
          : '••••';
      return 'Custom key ••••$tail';
    }
    if (_builtInKey != null && _builtInKey!.isNotEmpty) return keyStatusBuiltIn;
    return keyStatusNone;
  }

  /// Removes sensitive values from any diagnostic text before display/logging.
  static String redact(String input) => input.replaceAllMapped(
        RegExp(
          r'(authorization\s*[:=]\s*bearer\s+)[^\r\n,}]+',
          caseSensitive: false,
        ),
        (m) => '${m.group(1)}[REDACTED]',
      );
}
