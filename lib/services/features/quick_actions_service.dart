import 'dart:async';

import 'package:flutter/services.dart';

/// IDs installed as iOS home-screen quick actions.
abstract final class KernlQuickAction {
  static const playPause = 'play_pause';
  static const search = 'search';
  static const dj = 'dj';

  static const all = <String>[playPause, search, dj];
}

/// Installs and listens for UIApplication shortcut items.
class QuickActionsService {
  static final QuickActionsService instance = QuickActionsService._();

  QuickActionsService._() {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  factory QuickActionsService() => QuickActionsService._();

  static const MethodChannel _channel = MethodChannel(
    'com.kernl.quick_actions',
  );

  final StreamController<String> _actionsController =
      StreamController<String>.broadcast();

  bool _initialized = false;

  /// Emits the shortcut identifier when the app launches from a quick action.
  Stream<String> get actions => _actionsController.stream;
  Stream<String> get actionStream => actions;
  Stream<String> get onAction => actions;

  bool get isInitialized => _initialized;

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'onQuickAction':
        final action = call.arguments as String?;
        if (action != null && action.isNotEmpty && !_actionsController.isClosed) {
          _actionsController.add(action);
        }
        break;
      case 'onQuickActionsChanged':
        // Reserved for future native updates; no state kept on Dart side.
        break;
    }
    return null;
  }

  /// Single entry point: installs channels/items once.
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    try {
      await _channel.invokeMethod<bool>('install');
      // A cold launch can happen before Dart installed its handler; drain any
      // shortcut the native side cached during didFinishLaunching.
      final pending = await _channel.invokeMethod<String>('getPending');
      if (pending != null && pending.isNotEmpty && !_actionsController.isClosed) {
        _actionsController.add(pending);
      }
    } on MissingPluginException {
      // Non-iOS or helper not registered.
    } on PlatformException {
      // Quick actions are best effort.
    }
  }

  /// Reinstalls items, useful after a language change.
  Future<void> install() => init();

  Future<List<String>> currentActions() async {
    try {
      final reply = await _channel.invokeListMethod<String>('getActions');
      return reply ?? KernlQuickAction.all;
    } on MissingPluginException {
      return KernlQuickAction.all;
    } on PlatformException {
      return KernlQuickAction.all;
    }
  }

  Future<void> clear() async {
    try {
      await _channel.invokeMethod<bool>('clear');
    } on MissingPluginException {
      // Ignore.
    } on PlatformException {
      // Ignore.
    }
  }

  void dispose() {
    if (!_actionsController.isClosed) {
      _actionsController.close();
    }
    _channel.setMethodCallHandler(null);
  }
}

/// Legacy getter for compatibility.
QuickActionsService get quickActionsService => QuickActionsService.instance;
