import CoreSpotlight
import Flutter
import Foundation

/// Local CoreSpotlight indexing for tracks and playlists.
///
/// Uses CSSearchableIndex.default() only. Nothing is uploaded and no
/// entitlement or Associated Domains configuration is needed.
final class KernlSpotlightHandler: NSObject {
  static var shared: KernlSpotlightHandler?

  private let channel: FlutterMethodChannel
  private let trackDomain = "com.kernl.tracks"
  private let playlistDomain = "com.kernl.playlists"

  init(messenger: FlutterBinaryMessenger) {
    self.channel = FlutterMethodChannel(name: "com.kernl.spotlight",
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
    shared = KernlSpotlightHandler(messenger: messenger)
  }

  /// Called from AppDelegate's continueUserActivity.
  @discardableResult
  static func handle(userActivity: NSUserActivity) -> Bool {
    guard userActivity.activityType == CSSearchableItemActionType,
          let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier]
            as? String else {
      return false
    }
    shared?.channel.invokeMethod("onSpotlightOpen",
                                 arguments: ["identifier": identifier])
    return true
  }

  private func handle(_ call: FlutterMethodCall,
                      result: @escaping FlutterResult) {
    switch call.method {
    case "indexTrack":
      guard let args = call.arguments as? [String: Any] else {
        result(false)
        return
      }
      index(items: [trackItem(args)]) { result($0) }

    case "indexTracks":
      guard let wrapper = call.arguments as? [String: Any],
            let rawItems = wrapper["items"] as? [[String: Any]] else {
        result(false)
        return
      }
      index(items: rawItems.map { trackItem($0) }) { result($0) }

    case "indexPlaylist":
      guard let args = call.arguments as? [String: Any] else {
        result(false)
        return
      }
      index(items: [playlistItem(args)]) { result($0) }

    case "removeIdentifier":
      guard let identifier = call.arguments as? String else {
        result(false)
        return
      }
      CSSearchableIndex.default().deleteSearchableItems(
        withIdentifiers: [identifier]
      ) { error in
        result(error == nil)
      }

    case "removeAll":
      CSSearchableIndex.default().deleteAllSearchableItems { error in
        result(error == nil)
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func index(items: [CSSearchableItem],
                     completion: @escaping (Bool) -> Void) {
    guard !items.isEmpty else {
      completion(true)
      return
    }
    if #available(iOS 15.0, *) {
      CSSearchableIndex.default().indexSearchableItems(items) { error in
        completion(error == nil)
      }
    } else {
      completion(false)
    }
  }

  private func makeAttributes(contentType: String) -> CSSearchableItemAttributeSet {
    // Available on all supported iOS versions; the UTType-based initialiser
    // would require iOS 14+ and adds no value for a local-only index.
    CSSearchableItemAttributeSet(itemContentType: contentType)
  }

  private func trackItem(_ json: [String: Any]) -> CSSearchableItem {
    let id = json["id"] as? String ?? ""
    let source = json["source"] as? String ?? "youtube"
    let title = json["title"] as? String ?? "Untitled"
    let artist = json["artist"] as? String ?? "Unknown artist"

    let attributes = makeAttributes(contentType: "public.audio")
    attributes.title = title
    attributes.artist = artist
    attributes.contentDescription = "\(title) — \(artist)"
    attributes.duration = NSNumber(value: (json["duration"] as? NSNumber)?
      .doubleValue ?? 0)

    return CSSearchableItem(
      uniqueIdentifier: "track:\(source):\(id)",
      domainIdentifier: trackDomain,
      attributeSet: attributes
    )
  }

  private func playlistItem(_ json: [String: Any]) -> CSSearchableItem {
    let id = json["id"] as? String ?? ""
    let name = json["name"] as? String ?? "Playlist"
    let owner = json["owner"] as? String ?? ""

    let attributes = makeAttributes(contentType: "public.playlist")
    attributes.title = name
    attributes.artist = owner.isEmpty ? nil : owner
    attributes.contentDescription = owner.isEmpty
      ? "KERNL playlist: \(name)"
      : "KERNL playlist by \(owner): \(name)"

    return CSSearchableItem(
      uniqueIdentifier: "playlist:\(id)",
      domainIdentifier: playlistDomain,
      attributeSet: attributes
    )
  }
}
