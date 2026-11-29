import Flutter
import UIKit

/// Reports iOS accessibility settings to Flutter.
///
/// Reports:
/// - Reduce Transparency (UIAccessibility.isReduceTransparencyEnabled)
/// - Increase Contrast (UIAccessibility.isIncreaseContrastEnabled)
/// - Bold Text (UIAccessibility.isBoldTextEnabled)
/// - Reduce Motion (UIAccessibility.isReduceMotionEnabled)
class AccessibilityHandler: NSObject {
  private let channel: FlutterMethodChannel

  init(messenger: FlutterBinaryMessenger) {
    self.channel = FlutterMethodChannel(name: "com.kernl.accessibility",
                                        binaryMessenger: messenger)
    super.init()
    startMonitoring()
  }

  func startMonitoring() {
    // Report initial state
    channel.invokeMethod("onAccessibilitySettingsChanged", arguments: [
      "reduceTransparency": UIAccessibility.isReduceTransparencyEnabled,
      "increaseContrast": UIAccessibility.isIncreaseContrastEnabled,
      "boldText": UIAccessibility.isBoldTextEnabled,
      "reduceMotion": UIAccessibility.isReduceMotionEnabled,
    ])

    // Monitor for changes
    NotificationCenter.default.addObserver(self,
      selector: #selector(accessibilitySettingsDidChange),
      name: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
      object: nil)
    NotificationCenter.default.addObserver(self,
      selector: #selector(accessibilitySettingsDidChange),
      name: UIAccessibility.increaseContrastStatusDidChangeNotification,
      object: nil)
    NotificationCenter.default.addObserver(self,
      selector: #selector(accessibilitySettingsDidChange),
      name: UIAccessibility.boldTextStatusDidChangeNotification,
      object: nil)
    NotificationCenter.default.addObserver(self,
      selector: #selector(accessibilitySettingsDidChange),
      name: UIAccessibility.reduceMotionStatusDidChangeNotification,
      object: nil)
  }

  func stopMonitoring() {
    NotificationCenter.default.removeObserver(self)
  }

  @objc private func accessibilitySettingsDidChange() {
    channel.invokeMethod("onAccessibilitySettingsChanged", arguments: [
      "reduceTransparency": UIAccessibility.isReduceTransparencyEnabled,
      "increaseContrast": UIAccessibility.isIncreaseContrastEnabled,
      "boldText": UIAccessibility.isBoldTextEnabled,
      "reduceMotion": UIAccessibility.isReduceMotionEnabled,
    ])
  }
}

/// Registers accessibility platform channel.
func registerAccessibilityChannels(with registrar: FlutterPluginRegistrar) {
  AccessibilityHandler(messenger: registrar.messenger())
}
