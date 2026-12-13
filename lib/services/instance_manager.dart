/// Unified multi-tier instance manager for sub-second search and stream resolution.
///
/// Owns a single persistent Dio client (HTTP keep-alive) shared across all
/// metadata requests so TLS/TCP connections are reused. Manages three tiers —
/// Invidious, Piped, Cobalt — with a unified Future.any() race: every healthy
/// instance in a tier is probed in parallel and the fastest winner is used.
/// Instances returning 403, 429, Turnstile/Cloudflare challenges, or invalid
/// (non-JSON) responses are penalized with a cooldown so the race never keeps
/// retrying a blocked host.
library kernl.instance_manager;

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _rankedInstancesKey = 'kernl_ranked_instances';
const Duration _statsTimeout = Duration(milliseconds: 1500);
const Duration _instanceCooldown = Duration(seconds: 30);

/// Per-tier race timeouts. Cobalt POST / is slower (transcoding) so it gets a
/// longer window; Invidious/Piped stats are fast GETs.
const Duration _raceTimeoutInvidious = Duration(milliseconds: 1200);
const Duration _raceTimeoutPiped = Duration(milliseconds: 1200);
const Duration _raceTimeoutCobalt = Duration(seconds: 6);

/// Verified working API endpoints (fastest to slowest, measured 2026-11-30).
/// All are the actual API hosts, not root web portals.
const List<String> kSeedInvidiousMirrors = <String>[
  'https://tube.connect.cafe',   // 250ms
  'https://yewtu.be',            // 320ms
  'https://flokinet.to',         // 486ms
  'https://invidious.nerdvpn.de',// 572ms
  'https://inv.nadeko.net',      // 757ms
];

const List<String> kSeedPipedMirrors = <String>[
  'https://kavin.rocks',         // API host (multi-region CDN)
  'https://drgns.space',         // 551ms
];

const List<String> kSeedCobaltMirrors = <String>[
  'https://cobaltapi.squair.xyz',      // 299ms (API subdomain)
  'https://cobaltapi.kittycat.boo',    // 433ms (API subdomain)
  'https://cobalt.canine.tools',       // 369ms (API subdomain)
  'https://rue-cobalt.xenon.zone',     // 416ms
  'https://cobalt.tame.gg',            // 4514ms (API subdomain)
  'https://cobaltapi.cjs.nz',          // 1487ms
  'https://api.cobalt.liubquanti.click', // 2891ms
];

enum InstanceTier { invidious, piped, cobalt }

Duration _raceTimeoutFor(InstanceTier tier) {
  switch (tier) {
    case InstanceTier.invidious:
      return _raceTimeoutInvidious;
    case InstanceTier.piped:
      return _raceTimeoutPiped;
    case InstanceTier.cobalt:
      return _raceTimeoutCobalt;
  }
}

class MultiTierInstanceManager {
  MultiTierInstanceManager._();

  static final MultiTierInstanceManager instance = MultiTierInstanceManager._();

  late final Dio _dio;
  bool _disposed = false;

  /// Ranked working mirrors per tier, fastest first. Seeds lead until live
  /// benchmarking replaces them.
  final Map<InstanceTier, List<String>> _ranked = {
    InstanceTier.invidious: List<String>.from(kSeedInvidiousMirrors),
    InstanceTier.piped: List<String>.from(kSeedPipedMirrors),
    InstanceTier.cobalt: List<String>.from(kSeedCobaltMirrors),
  };

  /// Mirrors currently cooling down after a failure/timeout/Turnstile hit.
  final Map<String, DateTime> _cooldowns = <String, DateTime>{};

  /// Consecutive failure count per instance (used to escalate cooldown).
  final Map<String, int> _failureCount = <String, int>{};

  bool _refreshing = false;
  Future<void>? _refreshPromise;

  void init() {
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
    _failureCount.clear();
  }

  void setRankedForTest(InstanceTier tier, List<String> ranked) {
    _ranked[tier] = List<String>.from(ranked);
  }

  void setCooldownForTest(String url, DateTime until) {
    _cooldowns[url.trim().replaceAll(RegExp(r'/+$'), '')] = until;
  }

  /// Mark [baseUrl] as failed. 403/429/Turnstile/Cloudflare responses get a
  /// longer cooldown; ordinary timeouts get the standard cooldown. Instance is
  /// moved to the end of its tier list.
  void reportFailure(String baseUrl, {bool isHardFailure = false}) {
    final normalized = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final count = (_failureCount[normalized] ?? 0) + 1;
    _failureCount[normalized] = count;

    final cooldown = isHardFailure
        ? const Duration(minutes: 10)
        : _instanceCooldown * (count > 3 ? 3 : count);
    _cooldowns[normalized] = DateTime.now().add(cooldown);

    for (final tier in InstanceTier.values) {
      final list = _ranked[tier]!;
      if (list.remove(normalized)) {
        list.add(normalized);
        break;
      }
    }
    unawaited(_persist());
  }

  /// Record a successful use of [baseUrl]: clear its cooldown and failure count.
  void reportSuccess(String baseUrl) {
    final normalized = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    _failureCount.remove(normalized);
    _cooldowns.remove(normalized);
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
  /// /api/v1/stats in parallel, and merge live results ahead of the seeds.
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

  /// Unified Future.any() race across all available instances of [tier].
  ///
  /// Every instance is launched in parallel. The first one to return a
  /// successful result wins; all others are cancelled. Failures are reported
  /// immediately so the losing instances are cooled down for the next race.
  /// A per-tier timeout caps the worst case.
  Future<T> executeWithFailover<T>(
    Future<T> Function(String baseUrl) task, {
    required InstanceTier tier,
    CancelToken? cancelToken,
  }) async {
    final bases = _availableInstances(tier);
    if (bases.isEmpty) {
      throw StateError('No ${tier.name} instances are available.');
    }

    if (cancelToken?.isCancelled ?? false) {
      throw DioException(
        requestOptions: RequestOptions(path: ''),
        type: DioExceptionType.cancel,
      );
    }

    final completer = Completer<T>();
    final errors = <Object>[];
    var completed = 0;

    void completeWithError() {
      if (!completer.isCompleted) {
        completer.completeError(errors.isEmpty
            ? StateError('All ${tier.name} instances failed.')
            : errors.first);
      }
    }

    for (final base in bases) {
      if (cancelToken?.isCancelled ?? false) {
        completeWithError();
        return completer.future;
      }
      unawaited(
        task(base).then((result) {
          if (completer.isCompleted) return;
          reportSuccess(base);
          completed++;
          if (!completer.isCompleted) completer.complete(result);
        }).catchError((Object e, StackTrace st) {
          if (completer.isCompleted) return;
          completed++;
          final isHard = _isHardFailure(e);
          reportFailure(base, isHardFailure: isHard);
          errors.add(e);
          if (completed == bases.length && !completer.isCompleted) {
            completeWithError();
          }
        }),
      );
    }

    final result = await completer.future.timeout(
      _raceTimeoutFor(tier),
      onTimeout: () {
        // Timeout before any instance answered: cool down all instances that
        // haven't reported success yet and throw.
        for (final base in bases) {
          reportFailure(base);
        }
        throw TimeoutException('${tier.name} race timed out', _raceTimeoutFor(tier));
      },
    );
    return result;
  }

  /// Returns true if [e] is a hard failure (403, 429, Turnstile/Cloudflare)
  /// that deserves an extended cooldown.
  bool _isHardFailure(Object e) {
    if (e is DioException) {
      final status = e.response?.statusCode;
      if (status == 403 || status == 429) return true;
      final body = (e.response?.data?.toString() ?? '').toLowerCase();
      if (body.contains('turnstile')) return true;
      if (body.contains('cloudflare')) return true;
    }
    return false;
  }

  /// Validates that an HTTP response body is JSON (not HTML/Cloudflare).
  /// Throws if the body looks like HTML, so the racer branch loses and the
  /// next instance gets a chance.
  static void assertJsonBody(dynamic data, String tierName) {
    if (data == null) {
      throw Exception('${tierName.capitalize()} returned empty body');
    }
    final str = data.toString().trim();
    if (str.isEmpty) {
      throw Exception('${tierName.capitalize()} returned empty body');
    }
    final first = str[0];
    if (first != '{' && first != '[') {
      throw Exception(
        '${tierName.capitalize()} returned non-JSON (likely HTML or '
        'Cloudflare challenge): ${str.length > 80 ? str.substring(0, 80) : str}',
      );
    }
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

extension _StringX on String {
  String capitalize() => isEmpty ? this : '${this[0].toUpperCase()}${substring(1)}';
}
