import AVFoundation
import AVKit
import Flutter
import Foundation
import UIKit

/// Registers every optional KERNL system-integration channel.
///
/// All handlers are entitlement-free and guard newer APIs with `#available`.
func registerKernlFeaturesChannels(with registrar: FlutterPluginRegistrar) {
  let messenger = registrar.messenger()
  KernlVersionHandler.register(messenger: messenger)

  if #available(iOS 15.0, *) {
    PiPHandler.register(messenger: messenger)
    KernlDetentSheetHandler.register(messenger: messenger)
  } else {
    // Legacy fallback: report PiP as unavailable and let Dart show the
    // Material detent sheet instead.
    let pip = FlutterMethodChannel(name: "com.kernl.pip",
                                   binaryMessenger: messenger)
    pip.setMethodCallHandler { call, result in
      switch call.method {
      case "isAvailable", "start": result(false)
      case "stop": result(true)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  KernlQuickActionsHandler.register(messenger: messenger)
  KernlSpotlightHandler.register(messenger: messenger)
  KernlHandoffHandler.register(messenger: messenger)
  KernlShareHandler.register(messenger: messenger)
  KernlNotificationHandler.register(messenger: messenger)
}

/// Reports OS version and device shape so Dart can gate features without
/// guessing. iOS 15 is the baseline for PiP and detent sheets.
final class KernlVersionHandler: NSObject {
  static var shared: KernlVersionHandler?
  private let channel: FlutterMethodChannel

  init(messenger: FlutterBinaryMessenger) {
    self.channel = FlutterMethodChannel(name: "com.kernl.version",
                                        binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "unavailable", message: "Handler released",
                            details: nil))
        return
      }
      if call.method == "getPlatformInfo" {
        result(self.platformInfo())
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  static func register(messenger: FlutterBinaryMessenger) {
    shared = KernlVersionHandler(messenger: messenger)
  }

  private var isSimulator: Bool {
    #if targetEnvironment(simulator)
    return true
    #else
    return false
    #endif
  }

  private func platformInfo() -> [String: Any] {
    let systemVersion = UIDevice.current.systemVersion
    let major = Int(systemVersion.split(separator: ".").first ?? "") ?? 0

    var supportsPiP = false
    var supportsDetents = false
    if #available(iOS 15.0, *) {
      supportsDetents = true
      supportsPiP = AVPictureInPictureController.isPictureInPictureSupported()
        && !isSimulator
    }

    return [
      "platform": "ios",
      "systemVersion": systemVersion,
      "systemMajor": major,
      "isPhysicalDevice": !isSimulator,
      "isSimulator": isSimulator,
      "supportsPiP": supportsPiP,
      "supportsDetentSheets": supportsDetents,
      "supportsQuickActions": true,
      "supportsSpotlight": true,
      "supportsHandoff": true,
      "supportsNotifications": true,
    ]
  }
}
