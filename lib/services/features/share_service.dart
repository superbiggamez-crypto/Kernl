import 'package:flutter/services.dart';

/// Presents the native UIActivityViewController share sheet.
///
/// Uses only the Flutter engine's binary messenger; no extra dependency is
/// needed and non-iOS platforms return false.
class ShareService {
  static final ShareService instance = ShareService._();

  ShareService._();

  factory ShareService() => ShareService._();

  static const MethodChannel _channel = MethodChannel('com.kernl.share');

  /// Shares [text] and returns true when the sheet was presented.
  Future<bool> shareText(String text) async {
    if (text.trim().isEmpty) return false;
    try {
      final result = await _channel.invokeMethod<bool>(
        'shareText',
        <String, dynamic>{'text': text},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Convenience for sharing a track name/URL pair.
  Future<bool> shareTrack(String title, String artist, [String? url]) {
    final buffer = StringBuffer('$title — $artist');
    if (url != null && url.isNotEmpty) buffer.writeln(url);
    return shareText(buffer.toString());
  }
}

/// Legacy getter for compatibility.
ShareService get shareService => ShareService.instance;
