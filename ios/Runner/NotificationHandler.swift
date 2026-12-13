import Flutter
import Foundation
import UIKit
import UserNotifications

/// Schedules only the "next track" local notification.
///
/// Authorization is requested from the first `scheduleNextTrack` call, never at
/// launch. Later calls reuse the existing permission state.
final class KernlNotificationHandler: NSObject, UNUserNotificationCenterDelegate {
  static var shared: KernlNotificationHandler?
  private let channel: FlutterMethodChannel
  private let center = UNUserNotificationCenter.current()
  private let notificationID = "com.kernl.next_track"
  private var permissionRequested = false

  init(messenger: FlutterBinaryMessenger) {
    self.channel = FlutterMethodChannel(name: "com.kernl.notifications",
                                        binaryMessenger: messenger)
    super.init()
    center.delegate = self
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(false)
        return
      }
      self.handle(call, result: result)
    }
  }

  static func register(messenger: FlutterBinaryMessenger) {
    shared = KernlNotificationHandler(messenger: messenger)
  }

  private func handle(_ call: FlutterMethodCall,
                      result: @escaping FlutterResult) {
    switch call.method {
    case "scheduleNextTrack":
      guard let args = call.arguments as? [String: Any],
            let ms = (args["at"] as? NSNumber)?.doubleValue else {
        result(false)
        return
      }
      let title = args["title"] as? String ?? "Next track"
      let artist = args["artist"] as? String ?? "Unknown artist"
      schedule(title: title,
               artist: artist,
               at: Date(timeIntervalSince1970: ms / 1000.0),
               result: result)

    case "cancelNextTrack":
      center.removePendingNotificationRequests(withIdentifiers: [notificationID])
      result(true)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func ensurePermission(completion: @escaping (Bool) -> Void) {
    if permissionRequested {
      center.getNotificationSettings { settings in
        DispatchQueue.main.async {
          completion(settings.authorizationStatus == .authorized ||
                      settings.authorizationStatus == .provisional)
        }
      }
      return
    }

    permissionRequested = true
    if #available(iOS 15.0, *) {
      center.requestAuthorization(options: [.alert, .sound]) { granted, error in
        DispatchQueue.main.async {
          completion(granted && error == nil)
        }
      }
    } else {
      center.requestAuthorization(options: [.alert, .sound]) { granted, error in
        DispatchQueue.main.async {
          completion(granted && error == nil)
        }
      }
    }
  }

  private func schedule(title: String,
                        artist: String,
                        at date: Date,
                        result: @escaping FlutterResult) {
    guard date.timeIntervalSinceNow > 0 else {
      result(false)
      return
    }

    ensurePermission { [weak self] granted in
      guard let self = self else {
        result(false)
        return
      }
      guard granted else {
        result(false)
        return
      }

      self.center.removePendingNotificationRequests(
        withIdentifiers: [self.notificationID]
      )

      let content = UNMutableNotificationContent()
      content.title = "Next track"
      content.body = "\(title) — \(artist)"
      content.sound = .default

      let components = Calendar.current.dateComponents(
        [.year, .month, .day, .hour, .minute, .second],
        from: date
      )
      let trigger = UNCalendarNotificationTrigger(
        dateMatching: components,
        repeats: false
      )
      let request = UNNotificationRequest(
        identifier: self.notificationID,
        content: content,
        trigger: trigger
      )
      self.center.add(request) { error in
        DispatchQueue.main.async {
          result(error == nil)
        }
      }
    }
  }

  // MARK: - UNUserNotificationCenterDelegate

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if #available(iOS 14.0, *) {
      completionHandler([.banner, .sound])
    } else {
      completionHandler([.alert, .sound])
    }
  }
}
