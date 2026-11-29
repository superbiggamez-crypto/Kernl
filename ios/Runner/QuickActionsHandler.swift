import Flutter
import UIKit

/// Installs UIApplication.shortcutItems and forwards taps to Flutter.
/// Shortcut items require no entitlement.
final class KernlQuickActionsHandler: NSObject {
  static var shared: KernlQuickActionsHandler?
  private static var pendingType: String?

  private let channel: FlutterMethodChannel

  init(messenger: FlutterBinaryMessenger) {
    self.channel = FlutterMethodChannel(name: "com.kernl.quick_actions",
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
    shared = KernlQuickActionsHandler(messenger: messenger)
  }

  /// Called from AppDelegate for both hot and cold launches.
  @discardableResult
  static func handle(shortcutItem: UIApplicationShortcutItem) -> Bool {
    pendingType = shortcutItem.type
    shared?.emit(shortcutItem.type)
    return true
  }

  private func emit(_ type: String) {
    channel.invokeMethod("onQuickAction", arguments: type)
  }

  private func handle(_ call: FlutterMethodCall,
                      result: @escaping FlutterResult) {
    switch call.method {
    case "install":
      install()
      result(true)
    case "clear":
      UIApplication.shared.shortcutItems = nil
      result(true)
    case "getActions":
      result(Self.types())
    case "getPending":
      let pending = Self.pendingType
      Self.pendingType = nil
      result(pending)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func types() -> [String] {
    ["play_pause", "search", "dj"]
  }

  private func install() {
    if #available(iOS 15.0, *) {
      // SF Symbols-backed icons are available from iOS 13 onwards.
      let play = UIApplicationShortcutItem(
        type: "play_pause",
        localizedTitle: "Play / Pause",
        localizedSubtitle: "Resume your mix",
        icon: UIApplicationShortcutIcon(type: .play),
        userInfo: nil
      )
      let search = UIApplicationShortcutItem(
        type: "search",
        localizedTitle: "Search",
        localizedSubtitle: "Find a track",
        icon: UIApplicationShortcutIcon(type: .search),
        userInfo: nil
      )
      let dj = UIApplicationShortcutItem(
        type: "dj",
        localizedTitle: "DJ",
        localizedSubtitle: "Start a smart mix",
        icon: UIApplicationShortcutIcon(type: .audio),
        userInfo: nil
      )
      UIApplication.shared.shortcutItems = [play, search, dj]
    } else {
      // Same items without the iOS 15 subtitle polish.
      UIApplication.shared.shortcutItems = Self.types().map {
        UIApplicationShortcutItem(type: $0,
                                  localizedTitle: $0.capitalized,
                                  localizedSubtitle: nil,
                                  icon: nil,
                                  userInfo: nil)
      }
    }
  }
}
