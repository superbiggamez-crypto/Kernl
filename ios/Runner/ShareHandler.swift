import Flutter
import UIKit

/// Presents UIActivityViewController from the Flutter app's top view controller.
/// No share extension or extra dependency is required.
final class KernlShareHandler: NSObject {
  static var shared: KernlShareHandler?
  private let channel: FlutterMethodChannel

  init(messenger: FlutterBinaryMessenger) {
    self.channel = FlutterMethodChannel(name: "com.kernl.share",
                                        binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(false)
        return
      }
      if call.method == "shareText" {
        guard let args = call.arguments as? [String: Any],
              let text = args["text"] as? String, !text.isEmpty else {
          result(false)
          return
        }
        self.share(text: text, result: result)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  static func register(messenger: FlutterBinaryMessenger) {
    shared = KernlShareHandler(messenger: messenger)
  }

  private func share(text: String, result: @escaping FlutterResult) {
    guard #available(iOS 13.0, *), let root = Self.topViewController() else {
      result(false)
      return
    }

    let activity = UIActivityViewController(
      activityItems: [text],
      applicationActivities: nil
    )
    // iPad requires a popover anchor.
    activity.popoverPresentationController?.sourceView = root.view
    activity.popoverPresentationController?.sourceRect = CGRect(
      x: root.view.bounds.midX,
      y: root.view.bounds.midY,
      width: 1,
      height: 1
    )
    activity.popoverPresentationController?.permittedArrowDirections = .any

    root.present(activity, animated: true) {
      result(true)
    }
  }

  private static func topViewController(
    from base: UIViewController? = nil
  ) -> UIViewController? {
    let root: UIViewController?
    if let base = base {
      root = base
    } else if #available(iOS 13.0, *) {
      root = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }?
        .windows
        .first { $0.isKeyWindow }?
        .rootViewController
    } else {
      root = UIApplication.shared.keyWindow?.rootViewController
    }

    var current = root
    while let presented = current?.presentedViewController {
      current = presented
    }
    if let navigation = current as? UINavigationController {
      return topViewController(from: navigation.visibleViewController)
    }
    if let tab = current as? UITabBarController {
      return topViewController(from: tab.selectedViewController)
    }
    return current
  }
}
