import Flutter
import UIKit
import AVFoundation

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    // `registrar` is a method on FlutterPluginRegistry. Passing the bare
    // method reference used to send `(String) -> FlutterPluginRegistrar?`
    // into APIs that expect the registrar itself.
    let registrar = self.registrar(forPlugin: "KernlPlugins")!
    registerMediaPlatformViews(with: registrar)
    registerSystemMonitorChannels(with: registrar)
    registerAccessibilityChannels(with: registrar)
    registerKernlFeaturesChannels(with: registrar)

    // Cache a cold-launch shortcut until Dart installs its listener.
    if let shortcut = launchOptions?[.shortcutItem] as? UIApplicationShortcutItem {
      _ = KernlQuickActionsHandler.handle(shortcutItem: shortcut)
    }

    let secretsChannel = FlutterMethodChannel(
      name: "kernl/secrets",
      binaryMessenger: registrar.messenger()
    )
    secretsChannel.setMethodCallHandler { (call, result) in
      if call.method == "getNimKey" {
        result(KernlSecrets.nimKey())
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    // Enable spatial audio (multichannel content) on iOS 15+ so that
    // AVPlayer's spatial audio / "Spatialize Stereo" works with AirPods.
    do {
      try AVAudioSession.sharedInstance().setSupportsMultichannelContent(true)
    } catch {
      print("Kernl: Failed to set multichannel content: \(error)")
    }

    // Handle kernl:// URLs
    let channel = FlutterMethodChannel(
      name: "com.kernl.url_handler",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { (call, result) in
      if call.method == "getInitialUrl" {
        if let url = launchOptions?[.url] as? URL {
          result(url.absoluteString)
        } else {
          result(nil)
        }
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // Handle incoming URLs (e.g. kernl://play?id=...)
  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    let registrar = self.registrar(forPlugin: "KernlUrlHandler")!
    let channel = FlutterMethodChannel(
      name: "com.kernl.url_handler",
      binaryMessenger: registrar.messenger()
    )
    channel.invokeMethod("onUrl", arguments: url.absoluteString)
    return true
  }

  // MARK: - Home screen quick actions

  override func application(
    _ application: UIApplication,
    performActionFor shortcutItem: UIApplicationShortcutItem,
    completionHandler: @escaping (Bool) -> Void
  ) {
    completionHandler(KernlQuickActionsHandler.handle(shortcutItem: shortcutItem))
  }

  // MARK: - Spotlight and Handoff continuation

  override func application(
    _ application: UIApplication,
    continue userActivity: NSUserActivity,
    restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void
  ) -> Bool {
    if KernlSpotlightHandler.handle(userActivity: userActivity) {
      return true
    }
    return KernlHandoffHandler.handle(userActivity: userActivity)
  }
}
