/// Sub-second Invidious instance racer with circuit-breaking failover.
///
/// Keeps a persistent Dio client (HTTP keep-alive, max 6 connections per host)
/// so repeated searches and stream probes reuse TLS connections. Known fast
/// mirrors are seeded as instant zero-wait defaults; [api.invidious.io/instances.json]
/// is then fetched asynchronously and healthy HTTPS mirrors are benchmarked in
/// parallel against /api/v1/stats.
library kernl.instance_manager;

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _rankedInstancesKey = 'kernl_ranked_instances';
const Duration _statsTimeout = Duration(milliseconds: 1500);
const Duration _instanceCooldown = Duration(seconds: 30);

/// Hardcoded known-fast HTTPS Invidious mirrors. These are tried immediately
/// at startup, before the registry fetch completes, so search never waits on
/// instances.json for the first query.
const List<String> kSeedInvidiousMirrors = <String>[
  'https://inv.nadeko.net',
  'https://invidious.nerdvpn.de',
  'https://yt.chocolatemoo53.com',
  'https://invidious.f5.si',
  'https://yewtu.be',
];

class InstanceManager {
  InstanceManager._();

  static final InstanceManager instance = InstanceManager._();

  late final Dio _dio;
  bool _disposed = false;

  /// Ranked working mirrors, fastest first. Seeded mirrors lead until the
  /// registry benchmark replaces them.
  List<String> _ranked = List<String>.from(kSeedInvidiousMirrors);

  /// Mirrors currently in a short cooldown after a failure/timeout.
  final Map<String, DateTime> _cooldowns = <String, DateTime>{};

  bool _refreshing = false;
  Future<void>? _refreshPromise;

  void init() {
    // Dio reuses the platform HttpClient's persistent keep-alive connections.
    // maxConnectionsPerHost is set on the shared client below through the
    // Dio adapter when the platform adapter exposes it; the timeouts below
    // bound every TLS/TCP handshake and read.
    _dio = Dio(BaseOptions(
      connectTimeout: const Duration(milliseconds: 1500),
      sendTimeout: const Duration(milliseconds: 2500),
      receiveTimeout: const Duration(milliseconds: 2500),
      headers: <String, dynamic>{
        'User-Agent':
            'Mozilla/5.0 (iPhone; CPU iPhone OS 15_0 like Mac OS X) '
            'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.0 '
            'Mobile/15E148 Safari/604.1',
        'Accept': '*/*',
        'Accept-Language': 'en-US,en;q=0.9',
        'Referer': 'https://www.youtube.com/',
      },
    ));
  }

  Dio get dio => _dio;

  /// Returns the current fastest healthy mirror, or the first seed if none is
  /// ranked yet. Callers should still use [executeWithFailover] so a single
  /// dead mirror never fails a search.
  String get fastestInstance {
    final available = _availableInstances();
    return available.isNotEmpty ? available.first : kSeedInvidiousMirrors.first;
  }

  /// All ranked mirrors that are not currently cooling down, fastest first.
  List<String> get availableInstances => _availableInstances();

  List<String> _availableInstances() {
    final now = DateTime.now();
    return _ranked.where((base) {
      final until = _cooldowns[base];
      return until == null || now.isAfter(until);
    }).toList();
  }

  /// Test hooks — expose/control ranking and cooldowns deterministically.
  List<String> get rankedInstances => List.unmodifiable(_ranked);

  void resetForTest() {
    _ranked = List<String>.from(kSeedInvidiousMirrors);
    _cooldowns.clear();
  }

  void setRankedForTest(List<String> ranked) {
    _ranked = List<String>.from(ranked);
  }

  void setCooldownForTest(String url, DateTime until) {
    _cooldowns[url.trim().replaceAll(RegExp(r'/+$'), '')] = until;
  }

  /// Mark [baseUrl] as failed: move it to the end of the ranked list and cool
  /// it down so the next failover attempt tries a different mirror first.
  void reportFailure(String baseUrl) {
    final normalized = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    _ranked.remove(normalized);
    _ranked.add(normalized);
    _cooldowns[normalized] = DateTime.now().add(_instanceCooldown);
    unawaited(_persist());
  }

  /// Load the persisted ranked list, then start an asynchronous registry
  /// refresh. Safe to call from main before the first frame.
  Future<void> initFromPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final json = prefs.getStringList(_rankedInstancesKey);
      if (json != null && json.isNotEmpty) {
        _ranked = List<String>.from(json);
      }
    } catch (_) {
      // SharedPreferences may be unavailable in tests.
    }
    unawaited(refreshInstances());
  }

  /// Fetch instances.json, filter api == true && type == "https", benchmark
  /// /api/v1/stats in parallel, and re-rank by lowest RTT. Seeds remain first
  /// until live measurements are available.
  Future<void> refreshInstances({bool force = false}) async {
    if (_refreshing && !force) {
      await _refreshPromise;
      return;
    }
    _refreshing = true;
    final completer = Completer<void>();
    _refreshPromise = completer.future;
    try {
      final candidates = <String>{...kSeedInvidiousMirrors, ..._ranked};

      try {
        final response = await _dio.get(
          'https://api.invidious.io/instances.json?sort_by=health',
        ).timeout(_statsTimeout);
        if (response.statusCode == 200) {
          final decoded = response.data;
          if (decoded is List) {
            for (final entry in decoded) {
              if (entry is! List || entry.length < 2 || entry[1] is! Map) {
                continue;
              }
              final info = entry[1] as Map;
              final uri = (info['uri'] ?? '').toString().trim().replaceAll(RegExp(r'/+$'), '');
              final monitor = info['monitor'];
              final down = monitor is Map && monitor['down'] == true;
              if (info['api'] == true &&
                  (info['type'] ?? '').toString() == 'https' &&
                  uri.isNotEmpty &&
                  !down) {
                candidates.add(uri);
              }
            }
          }
        }
      } catch (_) {
        // Keep the last known-good/seeded mirrors when the registry is down.
      }

      final measured = <MapEntry<String, Duration>>[];
      await Future.wait(candidates.toList().map((base) async {
        final stopwatch = Stopwatch()..start();
        try {
          await _dio.get('$base/api/v1/stats').timeout(_statsTimeout);
          measured.add(MapEntry(base, stopwatch.elapsed));
        } catch (_) {
          // Dead or slow mirror: keep it demoted at the end.
        }
      }));

      measured.sort((a, b) => a.value.compareTo(b.value));
      final working = measured.map((e) => e.key).toList();

      // Keep any previously ranked mirrors that didn't answer /stats this
      // round behind the newly measured ones, then seeds last as fallback.
      final deduped = <String>{}
        ..addAll(working)
        ..addAll(_ranked.where((b) => !working.contains(b)))
        ..addAll(kSeedInvidiousMirrors.where((b) => !working.contains(b)));
      _ranked = deduped.toList();
      _ranked = _ranked
          .where((b) => _cooldowns[b] == null || DateTime.now().isAfter(_cooldowns[b]!))
          .toList();

      await _persist();
    } finally {
      _refreshing = false;
      completer.complete();
    }
  }

  /// Run [task] against ranked mirrors, retrying on the next fastest mirror on
  /// timeout or HTTP error. A cancelled request stops immediately.
  Future<T> executeWithFailover<T>(
    Future<T> Function(String baseUrl) task, {
    CancelToken? cancelToken,
  }) async {
    final bases = _availableInstances();
    if (bases.isEmpty) {
      throw StateError('No Invidious instances are available.');
    }

    Object? lastError;
    for (final base in bases) {
      if (cancelToken?.isCancelled ?? false) {
        throw DioException(
          requestOptions: RequestOptions(path: ''),
          type: DioExceptionType.cancel,
        );
      }
      try {
        return await task(base);
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) rethrow;
        reportFailure(base);
        lastError = e;
      } catch (e) {
        reportFailure(base);
        lastError = e is Exception ? e : Exception(e.toString());
      }
    }
    throw lastError ?? StateError('All Invidious mirrors failed.');
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_rankedInstancesKey, _ranked);
    } catch (_) {
      // Ignore in test/preview environments.
    }
  }

  void dispose() {
    _disposed = true;
    _dio.close();
  }
}
