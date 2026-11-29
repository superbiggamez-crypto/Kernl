import 'dart:async';
import 'package:flutter/services.dart';

/// Haptic feedback service using iOS UIFeedbackGenerator / Core Haptics.
///
/// Provides:
/// - Selection clicks for scrolling/picker changes
/// - Light impact for play/pause/like actions
/// - Medium/heavy impact for important actions
/// - Success/error patterns for completion/failure
/// - Respects system haptics settings
class HapticService {
  HapticService._();
  static final HapticService instance = HapticService._();

  final _lightImpact = HapticFeedback.lightImpact;
  final _mediumImpact = HapticFeedback.mediumImpact;
  final _heavyImpact = HapticFeedback.heavyImpact;
  final _selectionClick = HapticFeedback.selectionClick;
  final _success = HapticFeedback.selectionClick;

  /// Light impact - for play/pause, like, minor interactions
  void light() => _lightImpact();

  /// Medium impact - for more significant actions
  void medium() => _mediumImpact();

  /// Heavy impact - for major actions (delete, clear, etc.)
  void heavy() => _heavyImpact();

  /// Selection click - for scrolling, picker changes
  void selection() => _selectionClick();

  /// Success pattern - for completed actions (import done, download complete)
  void success() => _success();

  /// Error pattern - for failed actions
  void error() => _heavyImpact();
}

/// Legacy getter for compatibility.
HapticService get hapticService => HapticService.instance;
