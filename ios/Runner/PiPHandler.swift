import AVFoundation
import AVKit
import Flutter
import UIKit

/// iOS 15+ picture-in-picture bridge.
///
/// No entitlement is required. AVPictureInPictureController needs a REAL iOS
/// device and a video layer; the helper reports that capability to Dart and
/// safely no-ops otherwise.
@available(iOS 15.0, *)
final class PiPHandler: NSObject, AVPictureInPictureControllerDelegate {
  static var shared: PiPHandler?
  private let channel: FlutterMethodChannel
  private let player = AVPlayer()
  private var playerLayer: AVPlayerLayer?
  private var pipController: AVPictureInPictureController?
  private var hostingView: UIView?

  init(messenger: FlutterBinaryMessenger) {
    self.channel = FlutterMethodChannel(name: "com.kernl.pip",
                                        binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result) ?? result(false)
    }
    setup()
  }

  static func register(messenger: FlutterBinaryMessenger) {
    guard AVPictureInPictureController.isPictureInPictureSupported() else {
      let channel = FlutterMethodChannel(name: "com.kernl.pip",
                                         binaryMessenger: messenger)
      channel.setMethodCallHandler { call, result in
        switch call.method {
        case "isAvailable", "start": result(false)
        case "setVideoUrl": result(false)
        case "stop": result(true)
        default: result(FlutterMethodNotImplemented)
        }
      }
      return
    }
    shared = PiPHandler(messenger: messenger)
  }

  private func setup() {
    guard AVPictureInPictureController.isPictureInPictureSupported() else {
      notify(false)
      return
    }

    let layer = AVPlayerLayer(player: player)
    layer.frame = CGRect(x: 0, y: 0, width: 2, height: 2)
    layer.videoGravity = .resizeAspect
    layer.opacity = 0.01

    let host = UIView(frame: layer.frame)
    host.isUserInteractionEnabled = false
    host.backgroundColor = .clear
    host.layer.addSublayer(layer)

    if let window = Self.foregroundWindow() {
      window.addSubview(host)
    }

    hostingView = host
    playerLayer = layer
    pipController = AVPictureInPictureController(playerLayer: layer)
    pipController?.delegate = self
    notify(pipController != nil)
  }

  private static func foregroundWindow() -> UIWindow? {
    UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }?
      .windows
      .first { !$0.isHidden }
  }

  private func handle(_ call: FlutterMethodCall,
                      result: @escaping FlutterResult) {
    switch call.method {
    case "isAvailable":
      result(pipController != nil)
    case "setVideoUrl":
      guard let args = call.arguments as? [String: Any],
            let urlString = args["url"] as? String,
            let url = URL(string: urlString) else {
        result(false)
        return
      }
      player.replaceCurrentItem(with: AVPlayerItem(url: url))
      notify(pipController != nil)
      result(true)
    case "start":
      guard let pip = pipController, !pip.isPictureInPictureActive else {
        result(false)
        return
      }
      pip.startPictureInPicture()
      result(true)
    case "stop":
      guard let pip = pipController, pip.isPictureInPictureActive else {
        result(false)
        return
      }
      pip.stopPictureInPicture()
      result(true)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func notify(_ available: Bool) {
    channel.invokeMethod("onCapabilityChanged", arguments: available)
  }

  // MARK: - AVPictureInPictureControllerDelegate

  func pictureInPictureControllerDidStartPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    notify(true)
  }

  func pictureInPictureControllerDidStopPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    notify(true)
  }

  func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    failedToStartPictureInPictureWithError error: Error
  ) {
    print("Kernl: PiP start failed: \(error.localizedDescription)")
    notify(false)
  }
}
