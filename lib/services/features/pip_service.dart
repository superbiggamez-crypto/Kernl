import 'dart:async';

import 'package:flutter/services.dart';

import 'version_gate.dart';

/// Wraps the iOS 15+ AVPictureInPictureController bridge.
///
/// The helper reports capability changes through [capabilityStream]. On
/// unsupported devices every operation is a safe no-op.
class PiPService {
  static final PiPService instance = PiPService._();

  PiPService._() {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  /// Allows isolated instances in tests.
  factory PiPService() => PiPService._();

  static const MethodChannel _channel = MethodChannel('com.kernl.pip');

  final StreamController<bool> _capabilityController =
      StreamController<bool>.broadcast();

  bool _isAvailable = false;
  bool _checking = false;

  Stream<bool> get capabilityStream => _capabilityController.stream;
  Stream<bool> get availabilityStream => capabilityStream;

  bool get isAvailable => _isAvailable;
  bool get available => _isAvailable;

  /// Gate-aware check; does not invoke the native channel.
  bool get isSupported => supportsPiP();

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onCapabilityChanged') {
      _setAvailable(call.arguments as bool? ?? false);
    }
    return null;
  }

  void _setAvailable(bool value) {
    if (_isAvailable == value) return;
    _isAvailable = value;
    if (!_capabilityController.isClosed) {
      _capabilityController.add(value);
    }
  }

  /// Asks the Swift helper whether PiP can be started right now.
  Future<bool> checkAvailability() async {
    if (!isSupported) {
      _setAvailable(false);
      return false;
    }
    if (_checking) return _isAvailable;
    _checking = true;
    try {
      final result = await _channel.invokeMethod<bool>('isAvailable');
      _setAvailable(result ?? false);
    } on MissingPluginException {
      _setAvailable(false);
    } on PlatformException {
      _setAvailable(false);
    } finally {
      _checking = false;
    }
    return _isAvailable;
  }

  /// Supplies the video URL the native PiP layer should mirror.
  Future<bool> setVideoUrl(String url) async {
    if (url.trim().isEmpty || !isSupported) return false;
    try {
      final result = await _channel.invokeMethod<bool>(
        'setVideoUrl',
        <String, dynamic>{'url': url},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Enters picture-in-picture. Returns false when unavailable.
  Future<bool> start() async {
    if (!isSupported) return false;
    try {
      final result = await _channel.invokeMethod<bool>('start');
      _setAvailable(result ?? _isAvailable);
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Leaves picture-in-picture if active.
  Future<bool> stop() async {
    try {
      final result = await _channel.invokeMethod<bool>('stop');
      if (result == true) _setAvailable(true);
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  void dispose() {
    if (!_capabilityController.isClosed) {
      _capabilityController.close();
    }
  }
}

/// Legacy getter for compatibility.
PiPService get pipService => PiPService.instance;
