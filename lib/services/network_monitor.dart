import 'dart:async';
import 'package:flutter/services.dart';

/// Monitors network connectivity and quality using native iOS NWPathMonitor.
///
/// Provides real-time updates on:
/// - Connection status (online/offline)
/// - Interface type (Wi-Fi, cellular, wired, etc.)
/// - Cost constraints (expensive = cellular, constrained = low data mode)
class NetworkMonitor {
  NetworkMonitor._();
  static final NetworkMonitor instance = NetworkMonitor._();

  static const MethodChannel _channel = MethodChannel('com.kernl.network_monitor');

  final _connectionController = StreamController<bool>.broadcast();
  Stream<bool> get isConnectedStream => _connectionController.stream;

  final _cellularController = StreamController<bool>.broadcast();
  Stream<bool> get isCellularStream => _cellularController.stream;

  final _lowDataController = StreamController<bool>.broadcast();
  Stream<bool> get isLowDataModeStream => _lowDataController.stream;

  bool _isConnected = false;
  bool _isCellular = false;
  bool _isLowDataMode = false;

  bool get isConnected => _isConnected;
  bool get isCellular => _isCellular;
  bool get isLowDataMode => _isLowDataMode;

  NetworkMonitor() {
    _channel.setMethodCallHandler(_handleMethod);
    _channel.invokeMethod('startMonitoring');
  }

  Future<dynamic> _handleMethod(MethodCall call) async {
    switch (call.method) {
      case 'onConnectionChanged':
        final connected = call.arguments as bool;
        _isConnected = connected;
        _connectionController.add(connected);
        break;
      case 'onInterfaceChanged':
        final isCellular = call.arguments as bool;
        _isCellular = isCellular;
        _cellularController.add(isCellular);
        break;
      case 'onCostChanged':
        final isConstrained = call.arguments as bool;
        _isLowDataMode = isConstrained;
        _lowDataController.add(isConstrained);
        break;
    }
    return null;
  }

  void dispose() {
    _connectionController.close();
    _cellularController.close();
    _lowDataController.close();
  }
}

/// Legacy getter for compatibility.
NetworkMonitor get networkMonitor => NetworkMonitor.instance;
