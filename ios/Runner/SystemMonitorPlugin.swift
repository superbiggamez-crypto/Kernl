import Flutter
import UIKit
import Network
import Foundation

/// Monitors network connectivity using NWPathMonitor (iOS 12+).
/// Reports connection status, interface type (cellular vs Wi-Fi),
/// and cost constraints (low data mode).
class NetworkMonitorHandler: NSObject {
  static var shared: NetworkMonitorHandler?
  private let monitor = NWPathMonitor()
  private let channel: FlutterMethodChannel

  init(messenger: FlutterBinaryMessenger) {
    self.channel = FlutterMethodChannel(name: "com.kernl.network_monitor",
                                        binaryMessenger: messenger)
    super.init()
    startMonitoring()
  }

  func startMonitoring() {
    monitor.pathUpdateHandler = { [weak self] path in
      guard let self = self else { return }

      // Connection status
      let isConnected = path.status == .satisfied
      self.channel.invokeMethod("onConnectionChanged", arguments: isConnected)

      // Interface type - check if cellular
      let isCellular = path.usesInterfaceType(.cellular)
      self.channel.invokeMethod("onInterfaceChanged", arguments: isCellular)

      // Cost constraint - low data mode
      let isConstrained = path.isConstrained
      self.channel.invokeMethod("onCostChanged", arguments: isConstrained)
    }

    let queue = DispatchQueue(label: "com.kernl.network_monitor")
    monitor.start(queue: queue)
  }

  func stopMonitoring() {
    monitor.cancel()
  }
}

/// Monitors battery and thermal state using ProcessInfo (iOS 11+).
/// Reports low power mode status and thermal state changes.
class BatteryMonitorHandler: NSObject {
  static var shared: BatteryMonitorHandler?
  private let channel: FlutterMethodChannel
  private var thermalStateTimer: Timer?

  init(messenger: FlutterBinaryMessenger) {
    self.channel = FlutterMethodChannel(name: "com.kernl.battery_monitor",
                                        binaryMessenger: messenger)
    super.init()
    startMonitoring()
  }

  func startMonitoring() {
    // Check initial state
    let isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    channel.invokeMethod("onLowPowerModeChanged", arguments: isLowPower)

    let thermalState = ProcessInfo.processInfo.thermalState
    channel.invokeMethod("onThermalStateChanged",
                         arguments: thermalState.rawValue)

    // Monitor for changes
    NotificationCenter.default.addObserver(self,
      selector: #selector(didChangeLowPowerMode),
      name: Notification.Name.NSProcessInfoPowerStateDidChange,
      object: nil)

    // Poll thermal state every 5 seconds
    thermalStateTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
      guard let self = self else { return }
      let thermalState = ProcessInfo.processInfo.thermalState
      self.channel.invokeMethod("onThermalStateChanged",
                                arguments: thermalState.rawValue)
    }
  }

  func stopMonitoring() {
    NotificationCenter.default.removeObserver(self)
    thermalStateTimer?.invalidate()
    thermalStateTimer = nil
  }

  @objc private func didChangeLowPowerMode() {
    let isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    channel.invokeMethod("onLowPowerModeChanged", arguments: isLowPower)
  }
}

/// Registers system monitor platform channels.
func registerSystemMonitorChannels(with registrar: FlutterPluginRegistrar) {
  NetworkMonitorHandler.shared = NetworkMonitorHandler(messenger: registrar.messenger())
  BatteryMonitorHandler.shared = BatteryMonitorHandler(messenger: registrar.messenger())
}
