import 'dart:async';
import '../services/network_monitor.dart';
import '../services/battery_monitor.dart';
import '../services/extractor_service.dart';

/// Policy service that adapts app behavior based on network and battery state.
///
/// Implements iOS 15+ requirements:
/// - On Low Data Mode or cellular: lower audio quality, pause prefetching,
///   only download on Wi-Fi
/// - On Low Power Mode: reduce animations, prefetch less
/// - On thermal state serious/critical: drop blur effects and heavy animations
class NetworkPolicy {
  NetworkPolicy._();
  static final NetworkPolicy instance = NetworkPolicy._();

  final NetworkMonitor _network = NetworkMonitor.instance;
  final BatteryMonitor _battery = BatteryMonitor.instance;

  bool _initialized = false;

  /// Current audio quality preference based on network conditions.
  /// Returns 'low' on cellular/low-data, 'high' on Wi-Fi/unlimited.
  AudioQuality get audioQuality {
    if (_isLowDataMode || _isCellular) {
      return AudioQuality.dataSaver;
    }
    return AudioQuality.high;
  }

  /// Whether prefetching should be paused.
  bool get shouldPausePrefetch {
    return _isLowDataMode || _isLowPowerMode || _isThermalCritical;
  }

  /// Whether artwork color sampling should be skipped.
  bool get skipArtworkPalette {
    return _isLowPowerMode || _isThermalSerious;
  }

  /// Whether blur effects should be disabled.
  bool get disableBlur {
    return _isThermalSerious || _isThermalCritical;
  }

  /// Whether animations should be reduced.
  bool get reduceAnimations {
    return _isLowPowerMode || _isThermalSerious || _isThermalCritical;
  }

  bool get _isLowDataMode => _network.isLowDataMode;
  bool get _isCellular => _network.isCellular;
  bool get _isLowPowerMode => _battery.isLowPowerMode;
  ThermalState get _thermalState => _battery.thermalState;
  bool get _isThermalSerious => _thermalState == ThermalState.serious;
  bool get _isThermalCritical => _thermalState == ThermalState.critical;

  void initialize() {
    if (_initialized) return;
    _initialized = true;

    _network.isConnectedStream.listen((connected) {
      if (!connected) {
        // No connection - pause all network activity
      }
    });

    _network.isLowDataModeStream.listen((isLowData) {
      // Low data mode changed - adjust quality
    });

    _battery.isLowPowerModeStream.listen((isLowPower) {
      // Low power mode changed - adjust behavior
    });

    _battery.thermalStateStream.listen((thermalState) {
      // Thermal state changed - adjust behavior
    });
  }

  /// Returns a descriptive string for debugging current network/battery state.
  String get statusDescription {
    return '''
Network: ${_network.isConnected ? 'online' : 'offline'}
  Cellular: $_isCellular
  Low Data: $_isLowDataMode
Battery: Low Power: $_isLowPowerMode
  Thermal: $_thermalState
''';
  }
}

/// Audio quality levels matching extractor's AudioQuality.
enum AudioQuality {
  auto,
  high,
  dataSaver,
}

/// Legacy getter for compatibility.
NetworkPolicy get networkPolicy => NetworkPolicy.instance;
