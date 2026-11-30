/// Unified multi-tier instance manager for sub-second search and stream resolution.
///
/// Owns a single persistent Dio client (HTTP keep-alive, max 6 connections per
/// host) shared across all metadata requests so TLS/TCP connections are reused.
/// Manages three tiers — Invidious, Piped, Cobalt — with circuit-breaking
/// failover: a failed instance is demoted + cooled down and the next fastest
/// instance is tried immediately.
library kernl.instance_manager;

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _rankedInstancesKey = 'kernl_ranked_instances';
const Duration _statsTimeout = Duration(milliseconds: 1500);
const Duration _instanceCooldown = Duration(seconds: 30);

/// Hardcoded known-fast HTTPS Invidious mirrors. Tried immediately before the
/// registry fetch completes so search never waits on instances.json.
const List<String> kSeedInvidiousMirrors = <String>[
  'https://yewtu.be',
  'https://tube.connect.cafe',
  'https://invidious.nerdvpn.de',
  'https://inv.nadeko.net',
  'https://invidious.f5.si',
];

/// Hardcoded known-fast HTTPS Piped mirrors. More surviving public instances
/// than Invidious in 2026; Piped proxies streams so no Google request leaves
/// the client.
const List<String> kSeedPipedMirrors = <String>[
  'https://piped.video',
  'https://api.piped.video',
  'https://piped.kavin.rocks',
  'https://piped.adminforge.de',
  'https://piped.mint.lgbt',
  'https://piped.e4v5.com',
];

/// Hardcoded known-fast HTTPS Cobalt mirrors (from cobalt.directory).
const List<String> kSeedCobaltMirrors = <String>[
  'https://cobaltapi.cjs.nz',
  'https://api.cobalt.liubquanti.click',
  'https://rue-cobalt.xenon.zone',
  'https://cobalt.eversiege.network',
  'https://cobalt.tame.gg',
  'https://capi.3kh0.net',
];

enum InstanceTier { invidious, piped, cobalt }

class MultiTierInstanceManager {
  MultiTierInstanceManager._();

  static final MultiTierInstanceManager instance = MultiTierInstanceManager._();

  late final Dio _dio;
  bool _disposed = false;

  /// Ranked working mirrors per tier, fastest first.
  final Map<InstanceTier, List<String>> _ranked = {
    InstanceTier.invidious: List<String>.from(kSeedInvidiousMirrors),
    InstanceTier.piped: List<String>.from(kSeedPipedMirrors),
    InstanceTier.cobalt: List<String>.from(kSeedCobaltMirrors),
  };

  /// Mirrors currently cooling down after a failure/timeout.
  final Map<String, DateTime> _cooldowns = <String, DateTime>{};

  bool _refreshing = false;
  Future<void>? _refreshPromise;

  void init() {
    // Single shared Dio with persistent keep-alive connections reused across
    // every metadata request so repeated searches/streams skip TLS handshakes.
    // Dart's HttpClient pools connections by default (max 6 per host, 15s idle).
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
    // Keep-alive connection pooling is handled by Dart's HttpClient by
    // default; the shared Dio instance reuses it across all requests.
  }

  Dio get dio => _dio;

  List<String> _availableInstances(InstanceTier tier) {
    final now = DateTime.now();
    return _ranked[tier]!
        .where((base) {
          final until = _cooldowns[base];
          return until == null || now.isAfter(until);
        })
        .toList();
  }

  /// Test hooks — expose/control ranking and cooldowns deterministically.
  List<String> get rankedInvidious => List.unmodifiable(_ranked[InstanceTier.invidious]!);
  List<String> get rankedPiped => List.unmodifiable(_ranked[InstanceTier.piped]!);
  List<String> get rankedCobalt => List.unmodifiable(_ranked[InstanceTier.cobalt]!);

  List<String> get availableInvidious => _availableInstances(InstanceTier.invidious);
  List<String> get availablePiped => _availableInstances(InstanceTier.piped);
  List<String> get availableCobalt => _availableInstances(InstanceTier.cobalt);

  void resetForTest() {
    _ranked[InstanceTier.invidious] = List<String>.from(kSeedInvidiousMirrors);
    _ranked[InstanceTier.piped] = List<String>.from(kSeedPipedMirrors);
    _ranked[InstanceTier.cobalt] = List<String>.from(kSeedCobaltMirrors);
    _cooldowns.clear();
  }

  void setRankedForTest(InstanceTier tier, List<String> ranked) {
    _ranked[tier] = List<String>.from(ranked);
  }

  void setCooldownForTest(String url, DateTime until) {
    _cooldowns[url.trim().replaceAll(RegExp(r'/+$'), '')] = until;
  }

  /// Mark [baseUrl] as failed: move it to the end of its tier list and cool it
  /// down so the next failover attempt tries a different instance first.
  void reportFailure(String baseUrl) {
    final normalized = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    _cooldowns[normalized] = DateTime.now().add(_instanceCooldown);
    for (final tier in InstanceTier.values) {
      final list = _ranked[tier]!;
      if (list.remove(normalized)) {
        list.add(normalized);
        break;
      }
    }
    unawaited(_persist());
  }

  /// Load the persisted ranked lists, then start an asynchronous registry
  /// refresh. Safe to call from main before the first frame.
  Future<void> initFromPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final tier in InstanceTier.values) {
        final json = prefs.getStringList('${_rankedInstancesKey}_${tier.index}');
        if (json != null && json.isNotEmpty) {
          _ranked[tier] = List<String>.from(json);
        }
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
      // Invidious registry.
      try {
        final response = await _dio.get(
          'https://api.invidious.io/instances.json?sort_by=health',
        ).timeout(_statsTimeout);
        if (response.statusCode == 200) {
          final decoded = response.data;
          if (decoded is List) {
            final fresh = <String>[];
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
                  !down &&
                  !fresh.contains(uri)) {
                fresh.add(uri);
              }
            }
            _ranked[InstanceTier.invidious] = [
              ...fresh,
              ..._ranked[InstanceTier.invidious]!.where((b) => !fresh.contains(b)),
            ];
          }
        }
      } catch (_) {
        // Keep the last known-good/seeded mirrors when the registry is down.
      }

      // Benchmark /api/v1/stats in parallel for each tier.
      for (final tier in InstanceTier.values) {
        final candidates = List<String>.from(_ranked[tier]!);
        final measured = <MapEntry<String, Duration>>[];
        await Future.wait(candidates.map((base) async {
          final path = tier == InstanceTier.cobalt ? '/' : '/api/v1/stats';
          final stopwatch = Stopwatch()..start();
          try {
            await _dio.get('$base$path').timeout(_statsTimeout);
            measured.add(MapEntry(base, stopwatch.elapsed));
          } catch (_) {
            // Dead or slow instance: keep demoted.
          }
        }));
        measured.sort((a, b) => a.value.compareTo(b.value));
        final working = measured.map((e) => e.key).toList();
        final deduped = <String>{}
          ..addAll(working)
          ..addAll(_ranked[tier]!.where((b) => !working.contains(b)));
        _ranked[tier] = deduped.toList()
          ..where((b) => _cooldowns[b] == null || DateTime.now().isAfter(_cooldowns[b]!));
      }

      await _persist();
    } finally {
      _refreshing = false;
      completer.complete();
    }
  }

  /// Run [task] against ranked instances of [tier], retrying on the next
  /// fastest instance on timeout or HTTP error. A cancelled request stops
  /// immediately.
  Future<T> executeWithFailover<T>(
    Future<T> Function(String baseUrl) task, {
    required InstanceTier tier,
    CancelToken? cancelToken,
  }) async {
    final bases = _availableInstances(tier);
    if (bases.isEmpty) {
      throw StateError('No ${tier.name} instances are available.');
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
    throw lastError ?? StateError('All ${tier.name} instances failed.');
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final tier in InstanceTier.values) {
        await prefs.setStringList(
          '${_rankedInstancesKey}_${tier.index}',
          _ranked[tier]!,
        );
      }
    } catch (_) {
      // Ignore in test/preview environments.
    }
  }

  void dispose() {
    _disposed = true;
    _dio.close();
  }
}
