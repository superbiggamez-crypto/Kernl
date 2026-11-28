import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// A platform view that wraps iOS AVRoutePickerView.
/// Shows the system route picker (AirPlay, Bluetooth, etc.) when tapped.
/// Only available on iOS.
class AVRoutePickerView extends StatelessWidget {
  final double size;

  const AVRoutePickerView({super.key, this.size = 32});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: UiKitView(
        viewType: 'kernl.io/av_route_picker_view',
        creationParams: <String, dynamic>{},
        creationParamsCodec: const StandardMessageCodec(),
      ),
    );
  }
}

/// A platform view that wraps iOS MPVolumeView.
/// Shows a system volume slider that works with hardware volume buttons.
/// Only available on iOS.
class MPVolumeView extends StatelessWidget {
  final double size;

  const MPVolumeView({super.key, this.size = 200});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: 28,
      child: UiKitView(
        viewType: 'kernl.io/mp_volume_view',
        creationParams: <String, dynamic>{},
        creationParamsCodec: const StandardMessageCodec(),
      ),
    );
  }
}
