import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Capability gate for the optional iOS system integrations.
///
/// The pure-Dart portion is deliberately independent of any platform channel so
/// it can be unit tested. Pass an explicit [KernlVersionGate] to the top-level
/// helper functions in tests; apps should use [KernlVersionGate.detect] to fold
/// in the real device answer reported by the Swift helper.
class KernlVersionGate {
  static const MethodChannel _channel = MethodChannel('com.kernl.version');

  final TargetPlatform platform;
  final int? iosMajorVersion;
  final bool isPhysicalDevice;

  /// True when the detection channel answered on this device.
  final bool nativeAvailable;

  const KernlVersionGate({
    this.platform = TargetPlatform.iOS,
    this.iosMajorVersion,
    this.isPhysicalDevice = true,
    this.nativeAvailable = true,
  });

  /// Best-effort gate based on the platform Flutter was built for.
  ///
  /// An unknown iOS version is treated as iOS 15+ so modern devices do not
  /// lose features merely because native detection has not run yet.
  static KernlVersionGate get current =>
      KernlVersionGate(platform: defaultTargetPlatform);

  /// Builds a gate from the map returned by the Swift version helper.
  factory KernlVersionGate.fromNativeMap(Map<dynamic, dynamic> map) {
    final rawVersion = map['systemVersion']?.toString() ?? '';
    final parsedMajor = int.tryParse(rawVersion.split('.').first);
    final reportedMajor = map['systemMajor'];

    return KernlVersionGate(
      platform: _platformFromString(map['platform']?.toString()) ??
          TargetPlatform.iOS,
      iosMajorVersion:
          reportedMajor is num ? reportedMajor.toInt() : parsedMajor,
      isPhysicalDevice: map['isPhysicalDevice'] as bool? ?? true,
      nativeAvailable: true,
    );
  }

  static TargetPlatform? _platformFromString(String? value) {
    switch (value?.toLowerCase()) {
      case 'ios':
      case 'iphoneos':
        return TargetPlatform.iOS;
      case 'android':
        return TargetPlatform.android;
      case 'windows':
        return TargetPlatform.windows;
      case 'macos':
        return TargetPlatform.macOS;
      case 'linux':
        return TargetPlatform.linux;
      case 'fuchsia':
        return TargetPlatform.fuchsia;
      default:
        return null;
    }
  }

  /// Queries the native helper. Falls back to this gate if the channel is not
  /// installed (e.g. in unit tests or on non-iOS platforms).
  Future<KernlVersionGate> detect() async {
    try {
      final reply = await _channel.invokeMapMethod<dynamic, dynamic>(
        'getPlatformInfo',
      );
      if (reply != null && reply.isNotEmpty) {
        return KernlVersionGate.fromNativeMap(reply);
      }
    } on MissingPluginException {
      // Expected outside the iOS runner.
    } on PlatformException {
      // Native helper failed; keep the conservative default.
    }
    return this;
  }

  bool get isIOS => platform == TargetPlatform.iOS;
  bool get isAndroid => platform == TargetPlatform.android;

  /// Unknown iOS versions are assumed to be at least iOS 15.
  int get effectiveIOSMajor => iosMajorVersion ?? 15;

  bool get supportsIOS15Plus => isIOS && effectiveIOSMajor >= 15;
  bool get supportsIOS16Plus => isIOS && effectiveIOSMajor >= 16;
  bool get supportsIOS17Plus => isIOS && effectiveIOSMajor >= 17;

  /// Picture-in-Picture needs iOS 15+, a real device and a video layer.
  bool get supportsPiP => supportsIOS15Plus && isPhysicalDevice;

  bool get supportsQuickActions => isIOS;
  bool get supportsSpotlight => isIOS;
  bool get supportsHandoff => isIOS;
  bool get supportsShareSheet => isIOS;
  bool get supportsNotifications => isIOS;

  /// UISheetPresentationController detents were introduced in iOS 15.
  bool get supportsDetentSheets => supportsIOS15Plus;

  bool get supportsStateRestoration => true;

  bool supports(KernlFeature feature) {
    switch (feature) {
      case KernlFeature.pictureInPicture:
        return supportsPiP;
      case KernlFeature.quickActions:
        return supportsQuickActions;
      case KernlFeature.spotlight:
        return supportsSpotlight;
      case KernlFeature.handoff:
        return supportsHandoff;
      case KernlFeature.shareSheet:
        return supportsShareSheet;
      case KernlFeature.notifications:
        return supportsNotifications;
      case KernlFeature.detentSheets:
        return supportsDetentSheets;
      case KernlFeature.stateRestoration:
        return supportsStateRestoration;
    }
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'platform': platform.name,
        'iosMajorVersion': iosMajorVersion,
        'isPhysicalDevice': isPhysicalDevice,
        'nativeAvailable': nativeAvailable,
      };

  @override
  String toString() => 'KernlVersionGate(${toJson()})';
}

/// Individual capabilities exposed by [KernlVersionGate.supports].
enum KernlFeature {
  pictureInPicture,
  quickActions,
  spotlight,
  handoff,
  shareSheet,
  notifications,
  detentSheets,
  stateRestoration,
}

bool supportsIOS15Plus([KernlVersionGate? gate]) =>
    (gate ?? KernlVersionGate.current).supportsIOS15Plus;

bool supportsPiP([KernlVersionGate? gate]) =>
    (gate ?? KernlVersionGate.current).supportsPiP;

bool supportsQuickActions([KernlVersionGate? gate]) =>
    (gate ?? KernlVersionGate.current).supportsQuickActions;

bool supportsSpotlight([KernlVersionGate? gate]) =>
    (gate ?? KernlVersionGate.current).supportsSpotlight;

bool supportsHandoff([KernlVersionGate? gate]) =>
    (gate ?? KernlVersionGate.current).supportsHandoff;

bool supportsShareSheet([KernlVersionGate? gate]) =>
    (gate ?? KernlVersionGate.current).supportsShareSheet;

bool supportsNotifications([KernlVersionGate? gate]) =>
    (gate ?? KernlVersionGate.current).supportsNotifications;

bool supportsDetentSheets([KernlVersionGate? gate]) =>
    (gate ?? KernlVersionGate.current).supportsDetentSheets;
