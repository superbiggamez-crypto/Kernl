import 'package:flutter/services.dart';

/// Publishes the currently playing track as an NSUserActivity of type
/// `com.kernl.playing`. No Associated Domains entitlement is required because
/// no webpageURL is set.
class HandoffService {
  static final HandoffService instance = HandoffService._();

  HandoffService._();

  factory HandoffService() => HandoffService._();

  static const MethodChannel _channel = MethodChannel('com.kernl.handoff');
  static const activityType = 'com.kernl.playing';

  /// Updates the activity Swift will make current on this device.
  Future<bool> update(String trackTitle, String artist) async {
    try {
      final result = await _channel.invokeMethod<bool>('update', <String, dynamic>{
        'title': trackTitle,
        'artist': artist,
        'activityType': activityType,
      });
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Stops advertising the activity (e.g. when playback pauses).
  Future<bool> invalidate() async {
    try {
      final result = await _channel.invokeMethod<bool>('invalidate');
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}

/// Legacy getter for compatibility.
HandoffService get handoffService => HandoffService.instance;
