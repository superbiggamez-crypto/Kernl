import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kernl/services/features/version_gate.dart';

void main() {
  group('KernlVersionGate', () {
    test('iOS 15 physical device supports PiP and detents', () {
      const gate = KernlVersionGate(
        platform: TargetPlatform.iOS,
        iosMajorVersion: 15,
        isPhysicalDevice: true,
      );
      expect(gate.supportsIOS15Plus, isTrue);
      expect(gate.supportsPiP, isTrue);
      expect(gate.supportsDetentSheets, isTrue);
      expect(supportsPiP(gate), isTrue);
      expect(gate.supports(KernlFeature.pictureInPicture), isTrue);
    });

    test('iOS 14 and simulators do not support PiP', () {
      const old = KernlVersionGate(
        platform: TargetPlatform.iOS,
        iosMajorVersion: 14,
      );
      expect(old.supportsIOS15Plus, isFalse);
      expect(old.supportsPiP, isFalse);
      expect(old.supportsDetentSheets, isFalse);

      const simulator = KernlVersionGate(
        platform: TargetPlatform.iOS,
        iosMajorVersion: 17,
        isPhysicalDevice: false,
      );
      expect(simulator.supportsIOS15Plus, isTrue);
      expect(simulator.supportsPiP, isFalse);
      expect(simulator.supportsSpotlight, isTrue);
    });

    test('non-iOS platforms disable native-only capabilities', () {
      const android = KernlVersionGate(platform: TargetPlatform.android);
      expect(android.supportsIOS15Plus, isFalse);
      expect(android.supportsPiP, isFalse);
      expect(android.supportsQuickActions, isFalse);
      expect(android.supportsSpotlight, isFalse);
      expect(android.supportsHandoff, isFalse);
      expect(android.supportsShareSheet, isFalse);
      expect(android.supportsNotifications, isFalse);
      expect(android.supportsStateRestoration, isTrue);
    });

    test('unknown iOS version assumes iOS 15+', () {
      const gate = KernlVersionGate(platform: TargetPlatform.iOS);
      expect(gate.effectiveIOSMajor, 15);
      expect(supportsIOS15Plus(gate), isTrue);
      expect(supportsDetentSheets(gate), isTrue);
    });

    test('parses native platform info map', () {
      final gate = KernlVersionGate.fromNativeMap(<dynamic, dynamic>{
        'platform': 'ios',
        'systemVersion': '16.4.1',
        'isPhysicalDevice': false,
      });
      expect(gate.platform, TargetPlatform.iOS);
      expect(gate.iosMajorVersion, 16);
      expect(gate.isPhysicalDevice, isFalse);
      expect(gate.supportsIOS16Plus, isTrue);
      expect(gate.supportsIOS17Plus, isFalse);
      expect(gate.nativeAvailable, isTrue);
    });

    test('top-level helpers default to current platform', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      expect(supportsIOS15Plus(), isFalse);
      expect(supportsPiP(), isFalse);
    });
  });
}
