/// Single entry point for the optional KERNL iOS feature components.
library;

export 'clipboard_pattern_service.dart';
export 'handoff_service.dart';
export 'notification_service.dart';
export 'pip_service.dart';
export 'quick_actions_service.dart';
export 'share_service.dart';
export 'spotlight_service.dart';
export 'state_restoration_service.dart';
export 'version_gate.dart';

import 'clipboard_pattern_service.dart';
import 'handoff_service.dart';
import 'notification_service.dart';
import 'pip_service.dart';
import 'quick_actions_service.dart';
import 'share_service.dart';
import 'spotlight_service.dart';
import 'state_restoration_service.dart';
import 'version_gate.dart';

/// Facade the app can initialise once at startup.
///
/// Individual services remain available for focused wiring (for example the
/// player screen can call [HandoffService.update] directly).
class KernlFeatures {
  KernlFeatures._();

  static final KernlFeatures instance = KernlFeatures._();

  final PiPService pictureInPicture = PiPService.instance;
  final QuickActionsService quickActions = QuickActionsService.instance;
  final SpotlightService spotlight = SpotlightService.instance;
  final HandoffService handoff = HandoffService.instance;
  final ShareService share = ShareService.instance;
  final NotificationService notifications = NotificationService.instance;
  final StateRestorationService restoration = StateRestorationService.instance;
  final ClipboardPatternService clipboard = ClipboardPatternService.instance;

  KernlVersionGate _gate = KernlVersionGate.current;
  bool _initialized = false;

  KernlVersionGate get gate => _gate;

  Stream<bool> get pipCapability => pictureInPicture.capabilityStream;
  Stream<String> get quickActionSelected => quickActions.actions;
  Stream<String> get spotlightOpened => spotlight.openedIdentifiers;

  /// Detects platform capabilities and installs native channels once.
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    _gate = await _gate.detect();
    await restoration.init();
    await quickActions.init();
  }

  /// Re-reads native capability information after init.
  Future<KernlVersionGate> refreshCapabilities() async {
    _gate = await _gate.detect();
    return _gate;
  }

  void dispose() {
    pictureInPicture.dispose();
    quickActions.dispose();
    spotlight.dispose();
  }
}

/// Legacy alias.
KernlFeatures get kernlFeatures => KernlFeatures.instance;
