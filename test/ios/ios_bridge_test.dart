import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  String source(String name) => File('ios/Runner/$name').readAsStringSync();

  test('AppDelegate passes registrar instances, not method references', () {
    final app = source('AppDelegate.swift');
    expect(app.contains('with: self.registrar'), isFalse);
    expect(
      app.contains(
          'let registrar = self.registrar(forPlugin: "KernlPlugins")!'),
      isTrue,
    );
  });

  test('AVKit-backed views import AVKit and avoid view collisions', () {
    final route = source('AVRoutePickerViewPlugin.swift');
    final pip = source('PiPHandler.swift');
    final features = source('KernlFeaturesPlugin.swift');

    expect(route.contains('import AVKit'), isTrue);
    expect(pip.contains('import AVKit'), isTrue);
    expect(features.contains('import AVKit'), isTrue);
    expect(route.contains('private let view: AVRoutePickerView'), isFalse);
    expect(
        route.contains('private let routePicker: AVRoutePickerView'), isTrue);
    expect(route.contains('private let volumeView: MPVolumeView'), isTrue);
  });

  test('accessibility and low-power bridges use current iOS API names', () {
    final accessibility = source('AccessibilityPlugin.swift');
    final monitor = source('SystemMonitorPlugin.swift');

    expect(accessibility.contains('isIncreaseContrastEnabled'), isFalse);
    expect(accessibility.contains('isDarkerSystemColorsEnabled'), isTrue);
    expect(
      accessibility.contains('darkerSystemColorsStatusDidChangeNotification'),
      isTrue,
    );
    expect(
      monitor
          .contains('NSProcessInfo.isLowPowerModeEnabledDidChangeNotification'),
      isFalse,
    );
    expect(
      monitor.contains('Notification.Name.NSProcessInfoPowerStateDidChange'),
      isTrue,
    );
  });

  test('feature bridges are retained and version handler registers', () {
    final allSources = Directory('ios/Runner')
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.swift'))
        .map((file) => file.readAsStringSync())
        .join('\n');

    expect(
      source('KernlFeaturesPlugin.swift').contains(
        'static func register(messenger: FlutterBinaryMessenger)',
      ),
      isTrue,
    );
    for (final handler in [
      'PiPHandler',
      'KernlDetentSheetHandler',
      'KernlShareHandler',
      'KernlNotificationHandler',
      'AccessibilityHandler',
      'NetworkMonitorHandler',
      'BatteryMonitorHandler',
    ]) {
      expect(allSources.contains('_ = $handler('), isFalse, reason: handler);
    }
  });
}
