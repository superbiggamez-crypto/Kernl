import 'package:flutter/services.dart';

/// Schedules the single "next track" local notification.
///
/// Permission is requested by the Swift helper only on the first schedule
/// call; later calls reuse the existing authorization state.
class NotificationService {
  static final NotificationService instance = NotificationService._();

  NotificationService._();

  factory NotificationService() => NotificationService._();

  static const MethodChannel _channel = MethodChannel(
    'com.kernl.notifications',
  );

  /// Schedules a one-shot notification for [at].
  ///
  /// Returns true when the request was accepted by UNUserNotificationCenter.
  Future<bool> scheduleNextTrack(
    String title,
    String artist,
    DateTime at,
  ) async {
    try {
      final result = await _channel.invokeMethod<bool>(
        'scheduleNextTrack',
        <String, dynamic>{
          'title': title,
          'artist': artist,
          'at': at.millisecondsSinceEpoch,
        },
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Removes the pending next-track notification.
  Future<bool> cancelNextTrack() async {
    try {
      final result = await _channel.invokeMethod<bool>('cancelNextTrack');
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}

/// Legacy getter for compatibility.
NotificationService get notificationService => NotificationService.instance;
