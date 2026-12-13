import 'dart:async';

import 'package:flutter/services.dart';

import '../../models/playlist.dart';
import '../../models/track.dart';

/// Local CoreSpotlight indexing. No network access and no entitlement.
class SpotlightService {
  static final SpotlightService instance = SpotlightService._();

  SpotlightService._() {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  factory SpotlightService() => SpotlightService._();

  static const MethodChannel _channel = MethodChannel('com.kernl.spotlight');

  final StreamController<String> _openedController =
      StreamController<String>.broadcast();

  /// Emits the unique identifier of the item a user opened from Spotlight.
  Stream<String> get openedIdentifiers => _openedController.stream;
  Stream<String> get onOpened => openedIdentifiers;

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onSpotlightOpen') {
      final identifier = _identifierFrom(call.arguments);
      if (identifier != null && identifier.isNotEmpty && !_openedController.isClosed) {
        _openedController.add(identifier);
      }
    }
    return null;
  }

  static String? _identifierFrom(dynamic arguments) {
    if (arguments is String) return arguments;
    if (arguments is Map) {
      return arguments['identifier']?.toString();
    }
    return null;
  }

  /// Indexes one track. The payload is the model's JSON, which the Swift
  /// helper maps onto CSSearchableItemAttributeSet.
  Future<bool> indexTrack(Track track) async {
    try {
      final result = await _channel.invokeMethod<bool>(
        'indexTrack',
        track.toJson(),
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Indexes a playlist (without fetching its cover over the network).
  Future<bool> indexPlaylist(Playlist playlist) async {
    try {
      final payload = <String, dynamic>{
        ...playlist.toJson(),
        'itemType': 'playlist',
      };
      final result = await _channel.invokeMethod<bool>(
        'indexPlaylist',
        payload,
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Indexes several tracks in one batch.
  Future<bool> indexTracks(Iterable<Track> tracks) async {
    final items = tracks.map((track) => track.toJson()).toList();
    try {
      final result = await _channel.invokeMethod<bool>(
        'indexTracks',
        <String, dynamic>{'items': items},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> removeIdentifier(String identifier) async {
    try {
      final result = await _channel.invokeMethod<bool>(
        'removeIdentifier',
        identifier,
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Removes every item previously indexed by KERNL.
  Future<bool> removeAll() async {
    try {
      final result = await _channel.invokeMethod<bool>('removeAll');
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  void dispose() {
    if (!_openedController.isClosed) {
      _openedController.close();
    }
  }
}

/// Legacy getter for compatibility.
SpotlightService get spotlightService => SpotlightService.instance;
