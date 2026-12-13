import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Accessibility and display preferences service.
///
/// Monitors system accessibility settings and provides policies for the UI
/// to adapt accordingly:
/// - Reduce Transparency (iOS 8+): Replace blur/glass with solid surfaces
/// - Increase Contrast (iOS 8+): Brighter secondary text and borders
/// - Bold Text (iOS 7+): Heavier font weights
/// - Reduce Motion (iOS 7+): Crossfades instead of slides
/// - Dynamic Type: Honor user's text size
class AccessibilityService {
  AccessibilityService._();
  static final AccessibilityService instance = AccessibilityService._();

  static const MethodChannel _channel = MethodChannel('com.kernl.accessibility');

  final _reduceTransparencyController = StreamController<bool>.broadcast();
  Stream<bool> get isReduceTransparencyStream => _reduceTransparencyController.stream;

  final _increaseContrastController = StreamController<bool>.broadcast();
  Stream<bool> get isIncreaseContrastStream => _increaseContrastController.stream;

  final _boldTextController = StreamController<bool>.broadcast();
  Stream<bool> get isBoldTextStream => _boldTextController.stream;

  final _reduceMotionController = StreamController<bool>.broadcast();
  Stream<bool> get isReduceMotionStream => _reduceMotionController.stream;

  bool _isReduceTransparency = false;
  bool _isIncreaseContrast = false;
  bool _isBoldText = false;
  bool _isReduceMotion = false;

  bool get isReduceTransparency => _isReduceTransparency;
  bool get isIncreaseContrast => _isIncreaseContrast;
  bool get isBoldText => _isBoldText;
  bool get isReduceMotion => _isReduceMotion;

  AccessibilityService() {
    _channel.setMethodCallHandler(_handleMethod);
    _channel.invokeMethod('getAccessibilitySettings');
  }

  Future<dynamic> _handleMethod(MethodCall call) async {
    switch (call.method) {
      case 'onAccessibilitySettingsChanged':
        final map = call.arguments as Map<dynamic, dynamic>;
        _isReduceTransparency = map['reduceTransparency'] as bool? ?? false;
        _isIncreaseContrast = map['increaseContrast'] as bool? ?? false;
        _isBoldText = map['boldText'] as bool? ?? false;
        _isReduceMotion = map['reduceMotion'] as bool? ?? false;
        _reduceTransparencyController.add(_isReduceTransparency);
        _increaseContrastController.add(_isIncreaseContrast);
        _boldTextController.add(_isBoldText);
        _reduceMotionController.add(_isReduceMotion);
        break;
    }
    return null;
  }

  void dispose() {
    _reduceTransparencyController.close();
    _increaseContrastController.close();
    _boldTextController.close();
    _reduceMotionController.close();
  }
}

/// Legacy getter for compatibility.
AccessibilityService get accessibilityService => AccessibilityService.instance;
