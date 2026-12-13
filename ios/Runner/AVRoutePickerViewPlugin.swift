import AVKit
import Flutter
import MediaPlayer
import UIKit

/// A Flutter platform view that wraps AVRoutePickerView.
/// Shows the system route picker (AirPlay, Bluetooth, etc.) when tapped.
class AVRoutePickerViewFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    return AVRoutePickerViewPlatformView(
      frame: frame,
      viewIdentifier: viewId,
      arguments: args,
      messenger: messenger
    )
  }
}

class AVRoutePickerViewPlatformView: NSObject, FlutterPlatformView {
  // `view` is the FlutterPlatformView method, so the stored view needs a
  // different name.
  private let routePicker: AVRoutePickerView

  init(
    frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?,
    messenger: FlutterBinaryMessenger
  ) {
    self.routePicker = AVRoutePickerView(frame: frame)
    self.routePicker.tintColor = UIColor.white
    super.init()
  }

  func view() -> UIView {
    return routePicker
  }
}

/// A Flutter platform view that wraps MPVolumeView.
/// Shows a system volume slider.
class MPVolumeViewFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    return MPVolumeViewPlatformView(
      frame: frame,
      viewIdentifier: viewId,
      arguments: args,
      messenger: messenger
    )
  }
}

class MPVolumeViewPlatformView: NSObject, FlutterPlatformView {
  private let volumeView: MPVolumeView

  init(
    frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?,
    messenger: FlutterBinaryMessenger
  ) {
    self.volumeView = MPVolumeView(frame: frame)
    self.volumeView.tintColor = UIColor.white
    super.init()
  }

  func view() -> UIView {
    return volumeView
  }
}

/// Registers all media-related platform views with the Flutter engine.
func registerMediaPlatformViews(with registrar: FlutterPluginRegistrar) {
  registrar.register(
    AVRoutePickerViewFactory(messenger: registrar.messenger()),
    withId: "kernl.io/av_route_picker_view"
  )
  registrar.register(
    MPVolumeViewFactory(messenger: registrar.messenger()),
    withId: "kernl.io/mp_volume_view"
  )
}
