import 'dart:async';
import 'package:flutter/services.dart';

/// Monitors battery and thermal state using native iOS APIs.
///
/// Provides real-time updates on:
/// - Low power mode state
/// - Thermal state (nominal, fair, serious, critical)
class BatteryMonitor {
  BatteryMonitor._();
  static final BatteryMonitor instance = BatteryMonitor._();

  static const MethodChannel _channel = MethodChannel('com.kernl.battery_monitor');

  final _lowPowerController = StreamController<bool>.broadcast();
  Stream<bool> get isLowPowerModeStream => _lowPowerController.stream;

  final _thermalController = StreamController<ThermalState>.broadcast();
  Stream<ThermalState> get thermalStateStream => _thermalController.stream;

  bool _isLowPowerMode = false;
  ThermalState _thermalState = ThermalState.nominal;

  bool get isLowPowerMode => _isLowPowerMode;
  ThermalState get thermalState => _thermalState;

  BatteryMonitor() {
    _channel.setMethodCallHandler(_handleMethod);
    _channel.invokeMethod('startMonitoring');
  }

  Future<dynamic> _handleMethod(MethodCall call) async {
    switch (call.method) {
      case 'onLowPowerModeChanged':
        final isLowPower = call.arguments as bool;
        _isLowPowerMode = isLowPower;
        _lowPowerController.add(isLowPower);
        break;
      case 'onThermalStateChanged':
        final thermalStateValue = call.arguments as int;
        _thermalState = ThermalState.values[thermalStateValue];
        _thermalController.add(_thermalState);
        break;
    }
    return null;
  }

  void dispose() {
    _lowPowerController.close();
    _thermalController.close();
  }
}

/// Thermal state of the device.
enum ThermalState {
  nominal,
  fair,
  serious,
  critical,
}

/// Legacy getter for compatibility.
BatteryMonitor get batteryMonitor => BatteryMonitor.instance;
