import Flutter
import UIKit

/// Presents action sheets backed by UISheetPresentationController detents.
/// Requires iOS 15+ and no entitlement; Dart falls back to Material on older
/// systems.
@available(iOS 15.0, *)
final class KernlDetentSheetHandler: NSObject,
                                     UISheetPresentationControllerDelegate {
  static var shared: KernlDetentSheetHandler?
  private let channel: FlutterMethodChannel
  private var pendingResult: FlutterResult?

  init(messenger: FlutterBinaryMessenger) {
    self.channel = FlutterMethodChannel(name: "com.kernl.detent_sheet",
                                        binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      if call.method == "present" {
        self.present(call, result: result)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  static func register(messenger: FlutterBinaryMessenger) {
    shared = KernlDetentSheetHandler(messenger: messenger)
  }

  private func present(_ call: FlutterMethodCall,
                       result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: Any],
          let title = args["title"] as? String,
          let actions = args["actions"] as? [String],
          !actions.isEmpty,
          let root = Self.topViewController() else {
      result(nil)
      return
    }

    let message = args["message"] as? String
    let useLarge = (args["detent"] as? String) == "large"
    let alert = UIAlertController(title: title,
                                  message: message,
                                  preferredStyle: .actionSheet)

    pendingResult = result
    for (index, actionTitle) in actions.enumerated() {
      alert.addAction(UIAlertAction(title: actionTitle,
                                    style: .default) { [weak self] _ in
        self?.finish(index)
      })
    }
    alert.addAction(UIAlertAction(title: "Cancel",
                                  style: .cancel) { [weak self] _ in
      self?.finish(nil)
    })

    alert.sheetPresentationController?.detents = [
      useLarge ? .large() : .medium()
    ]
    alert.sheetPresentationController?.prefersGrabberVisible = true
    alert.sheetPresentationController?.delegate = self

    // iPad action sheets must be anchored to a view.
    alert.popoverPresentationController?.sourceView = root.view
    alert.popoverPresentationController?.sourceRect = CGRect(
      x: root.view.bounds.midX,
      y: root.view.bounds.maxY,
      width: 1,
      height: 1
    )
    alert.popoverPresentationController?.permittedArrowDirections = .any

    root.present(alert, animated: true)
  }

  private func finish(_ index: Int?) {
    let result = pendingResult
    pendingResult = nil
    result?(index)
  }

  // MARK: - UISheetPresentationControllerDelegate

  func presentationControllerDidDismiss(
    _ presentationController: UIPresentationController
  ) {
    finish(nil)
  }

  private static func topViewController(
    from base: UIViewController? = nil
  ) -> UIViewController? {
    let root: UIViewController?
    if let base = base {
      root = base
    } else {
      root = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }?
        .windows
        .first { $0.isKeyWindow }?
        .rootViewController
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
