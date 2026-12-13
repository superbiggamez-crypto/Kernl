import Flutter
import Foundation

/// Publishes playback as an NSUserActivity without Associated Domains.
/// The activity type is stable so other nearby Apple devices can continue it.
final class KernlHandoffHandler: NSObject {
  static var shared: KernlHandoffHandler?

  private let channel: FlutterMethodChannel
  private let activityType = "com.kernl.playing"
  private var activity: NSUserActivity?

  init(messenger: FlutterBinaryMessenger) {
    self.channel = FlutterMethodChannel(name: "com.kernl.handoff",
                                        binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(false)
        return
      }
      self.handle(call, result: result)
    }
  }

  static func register(messenger: FlutterBinaryMessenger) {
    shared = KernlHandoffHandler(messenger: messenger)
  }

  /// Called from AppDelegate when a Handoff activity arrives.
  @discardableResult
  static func handle(userActivity: NSUserActivity) -> Bool {
    guard userActivity.activityType == "com.kernl.playing" else { return false }
    shared?.channel.invokeMethod("onHandoff", arguments: userActivity.userInfo ?? [:])
    return true
  }

  private func handle(_ call: FlutterMethodCall,
                      result: @escaping FlutterResult) {
    switch call.method {
    case "update":
      guard let args = call.arguments as? [String: Any] else {
        result(false)
        return
      }
      let title = args["title"] as? String ?? "Untitled"
      let artist = args["artist"] as? String ?? "Unknown artist"
      update(title: title, artist: artist)
      result(true)

    case "invalidate":
      activity?.invalidate()
      activity = nil
      result(true)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func update(title: String, artist: String) {
    if #available(iOS 15.0, *) {
      // A fresh activity per track keeps Handoff payloads unambiguous.
      activity?.invalidate()
      let next = NSUserActivity(activityType: activityType)
      next.title = "\(title) — \(artist)"
      next.userInfo = ["title": title, "artist": artist]
      next.isEligibleForHandoff = true
      next.isEligibleForSearch = false
      next.isEligibleForPublicIndexing = false
      // No webpageURL is set: no Associated Domains entitlement required.
      next.becomeCurrent()
      activity = next
    } else {
      activity?.invalidate()
      activity = nil
    }
  }
}
