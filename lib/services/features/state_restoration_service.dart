import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Serializable snapshot of the part of KERNL's UI worth restoring.
class KernlRestorationState {
  final int tab;
  final String route;
  final Duration position;
  final DateTime? savedAt;

  const KernlRestorationState({
    this.tab = 0,
    this.route = '',
    this.position = Duration.zero,
    this.savedAt,
  });

  static const initial = KernlRestorationState();

  Map<String, dynamic> toJson() => <String, dynamic>{
        'tab': tab,
        'route': route,
        'positionMs': position.inMilliseconds,
        'savedAt': savedAt?.toIso8601String(),
      };

  factory KernlRestorationState.fromJson(Map<String, dynamic> json) {
    final tab = (json['tab'] as num?)?.toInt() ?? 0;
    final route = (json['route'] as String?) ?? '';
    final positionMs = (json['positionMs'] as num?)?.toInt() ?? 0;
    final rawSavedAt = json['savedAt'] as String?;
    return KernlRestorationState(
      tab: tab < 0 ? 0 : tab,
      route: route,
      position: Duration(milliseconds: positionMs < 0 ? 0 : positionMs),
      savedAt: rawSavedAt == null ? null : DateTime.tryParse(rawSavedAt),
    );
  }

  KernlRestorationState copyWith({
    int? tab,
    String? route,
    Duration? position,
    DateTime? savedAt,
    bool clearSavedAt = false,
  }) {
    return KernlRestorationState(
      tab: tab ?? this.tab,
      route: route ?? this.route,
      position: position ?? this.position,
      savedAt: clearSavedAt ? null : savedAt ?? this.savedAt,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KernlRestorationState &&
          tab == other.tab &&
          route == other.route &&
          position == other.position &&
          savedAt == other.savedAt;

  @override
  int get hashCode => Object.hash(tab, route, position, savedAt);

  @override
  String toString() => 'KernlRestorationState(${toJson()})';
}

/// Stores the last tab, route and player position with SharedPreferences.
///
/// Values are kept as one JSON blob so restore is a single read and future
/// fields can be added without extra keys. An injected [SharedPreferences]
/// instance keeps the service easy to drive from tests.
class StateRestorationService {
  static final StateRestorationService instance =
      StateRestorationService._();

  StateRestorationService._();

  factory StateRestorationService({SharedPreferences? preferences}) =>
      StateRestorationService._with(preferences);

  StateRestorationService._with(this._preferences);

  static const storageKey = 'kernl.features.restoration.v1';

  SharedPreferences? _preferences;

  Future<SharedPreferences> get _store async {
    final injected = _preferences;
    if (injected != null) return injected;
    return SharedPreferences.getInstance();
  }

  /// Warms up the preferences instance during app start.
  Future<SharedPreferences> init() => _store;

  /// Persists a merged snapshot. Any omitted field keeps its stored value.
  Future<KernlRestorationState> save({
    int? tab,
    String? route,
    Duration? position,
  }) async {
    final current = await restore();
    final next = current.copyWith(
      tab: tab,
      route: route,
      position: position,
      savedAt: DateTime.now(),
    );
    final prefs = await _store;
    await prefs.setString(storageKey, jsonEncode(next.toJson()));
    return next;
  }

  Future<KernlRestorationState> saveTab(int tab) => save(tab: tab);

  Future<KernlRestorationState> saveRoute(String route) =>
      save(route: route);

  Future<KernlRestorationState> savePlayerPosition(Duration position) =>
      save(position: position);

  /// Reads the stored snapshot, falling back to [KernlRestorationState.initial].
  Future<KernlRestorationState> restore() async {
    final prefs = await _store;
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return KernlRestorationState.initial;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return KernlRestorationState.fromJson(decoded);
      }
      if (decoded is Map) {
        return KernlRestorationState.fromJson(
          Map<String, dynamic>.from(decoded),
        );
      }
    } on FormatException {
      // Corrupt entry: treat as a fresh start.
    } on TypeError {
      // Unexpected shape: treat as a fresh start.
    }
    return KernlRestorationState.initial;
  }

  /// Pure serialization helper exposed for tests and migration tooling.
  KernlRestorationState deserialize(Map<String, dynamic> json) =>
      KernlRestorationState.fromJson(json);

  Future<void> clear() async {
    final prefs = await _store;
    await prefs.remove(storageKey);
  }
}

/// Legacy getter for compatibility.
StateRestorationService get stateRestorationService =>
    StateRestorationService.instance;
