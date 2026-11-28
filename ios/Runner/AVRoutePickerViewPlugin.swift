import Flutter
import UIKit
import MediaPlayer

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
  private let view: AVRoutePickerView

  init(
    frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?,
    messenger: FlutterBinaryMessenger
  ) {
    self.view = AVRoutePickerView(frame: frame)
    self.view.tintColor = UIColor.white
    super.init()
  }

  func view() -> UIView {
    return view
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
  private let view: MPVolumeView

  init(
    frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?,
    messenger: FlutterBinaryMessenger
  ) {
    self.view = MPVolumeView(frame: frame)
    self.view.tintColor = UIColor.white
    super.init()
  }

  func view() -> UIView {
    return view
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
