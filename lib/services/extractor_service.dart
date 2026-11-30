import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/track.dart';
import 'secure_storage.dart';

enum AudioQuality { auto, high, dataSaver }

class YouTubePlaylistRecommendation {
  const YouTubePlaylistRecommendation({
    required this.id,
    required this.title,
    required this.author,
    required this.videoCount,
    this.thumbnailUrl,
  });

  final String id;
  final String title;
  final String author;
  final int videoCount;
  final String? thumbnailUrl;
}

class ExtractionException implements Exception {
  final String message;
  const ExtractionException(this.message);

  @override
  String toString() => 'ExtractionException: $message';
}

/// A resolver tried to hand the player a direct (non-proxied) video/audio CDN
/// URL. KERNL only plays streams that have been relayed by a proxy tier.
class DirectStreamException extends ExtractionException {
  const DirectStreamException(super.message);

  @override
  String toString() => 'DirectStreamException: $message';
}

/// Every proxy tier was unavailable. Playback is never blocked waiting for a
/// retry: callers surface this immediately while [ExtractorService.retryWhenServersBusy]
/// keeps probing in the background.
class BusyServersException extends ExtractionException {
  const BusyServersException([
    super.message = 'All servers are busy. Retrying…',
  ]);

  @override
  String toString() => 'BusyServersException: $message';
}

/// Direct YouTube / video-audio CDN hosts that must never be played directly.
/// Subdomains (e.g. `r5---sn-xxx.googlevideo.com`) are covered too.
const Set<String> kDirectVideoHosts = <String>{
  'youtube.com',
  'youtu.be',
  'youtube-nocookie.com',
  'googlevideo.com',
  'ytimg.com',
  'ggpht.com',
  'gvt1.com',
  'video.google.com',
  'youtube.googleapis.com',
  'youtubei.googleapis.com',
  // SoundCloud's public CDN is likewise not a proxy.
  'soundcloud.com',
  'sndcdn.com',
};

bool _isDirectVideoHost(String host) {
  final normalized = host.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
  if (normalized.isEmpty) return false;
  for (final blocked in kDirectVideoHosts) {
    if (normalized == blocked || normalized.endsWith('.$blocked')) return true;
  }
  return false;
}

/// Throws [DirectStreamException] when [url] points at YouTube itself or at a
/// direct video/audio CDN instead of one of the proxy tiers.
///
/// This is deliberately top-level so it can be unit-tested without a network
/// client. Call it for every resolved candidate before the URL is accepted.
void assertNotDirectYouTube(Uri url) {
  if (_isDirectVideoHost(url.host)) {
    throw DirectStreamException(
      'Refusing non-proxied stream host: ${url.host}',
    );
  }
}

/// The exact cobalt v10 request body KERNL sends. Kept top-level so tests can
/// assert the payload without reaching into private methods.
Map<String, dynamic> buildCobaltPayload(String sourceUrl) => <String, dynamic>{
      'url': sourceUrl,
      'downloadMode': 'audio',
      'audioFormat': 'mp3',
      'alwaysProxy': true,
    };

class _CobaltAuthException extends ExtractionException {
  const _CobaltAuthException(super.message);

  @override
  String toString() => 'CobaltAuthException: $message';
}

/// Minimal keychain-backed store used for personal server API keys. Keys are
/// never written to SharedPreferences.
abstract class ServerSecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class _KeychainServerSecretStore implements ServerSecretStore {
  const _KeychainServerSecretStore();

  @override
  Future<String?> read(String key) => SecureStorage.instance.read(key);

  @override
  Future<void> write(String key, String value) =>
      SecureStorage.instance.write(key, value);

  @override
  Future<void> delete(String key) => SecureStorage.instance.delete(key);
}

/// Observable state for the "All servers are busy. Retrying…" flow.
class BusyRetryStatus {
  /// 0 = initial notice, 1 = first (5s) retry, 2 = second (15s) retry.
  final int attempt;
  final Duration nextRetryIn;
  final bool done;
  final List<StreamCandidate>? candidates;

  const BusyRetryStatus._({
    required this.attempt,
    required this.nextRetryIn,
    required this.done,
    this.candidates,
  });

  factory BusyRetryStatus.busy({
    required int attempt,
    required Duration nextRetryIn,
  }) =>
      BusyRetryStatus._(
        attempt: attempt,
        nextRetryIn: nextRetryIn,
        done: false,
      );

  factory BusyRetryStatus.resolved(List<StreamCandidate> candidates) =>
      BusyRetryStatus._(
        attempt: 2,
        nextRetryIn: Duration.zero,
        done: true,
        candidates: candidates,
      );

  factory BusyRetryStatus.exhausted() => BusyRetryStatus._(
        attempt: 2,
        nextRetryIn: Duration.zero,
        done: true,
      );

  static const String busyMessage = 'All servers are busy. Retrying…';

  String get message => done
      ? (candidates == null
          ? 'All servers are busy. Please try again.'
          : 'A proxy server is available again.')
      : busyMessage;

  bool get isRetrying => !done;
}

/// Retry schedule used when every proxy tier is busy: 5s, then 15s.
const Duration kBusyRetryFirstDelay = Duration(seconds: 5);
const Duration kBusyRetrySecondDelay = Duration(seconds: 15);

/// Maximum time spent collecting candidates from every proxy tier. Each tier
/// still has its own shorter timeout; this is the overall ceiling before the
/// fastest-response ranking begins.
const Duration kCandidateResolveBudget = Duration(seconds: 3);

/// Thrown when a superseded search is cancelled. Callers should ignore it.
class SearchCancelled implements Exception {
  const SearchCancelled();

  @override
  String toString() => 'SearchCancelled';
}

class _EmptyYouTubeSearchResult implements Exception {
  const _EmptyYouTubeSearchResult();
}

/// A personal Invidious/Piped/cobalt server added by the user in Settings.
class PersonalServer {
  final String url;
  final String type; // 'invidious', 'piped', 'cobalt'
  final String? apiKey; // optional API key for cobalt

  const PersonalServer({
    required this.url,
    required this.type,
    this.apiKey,
  });
}

/// One resolved stream candidate, in priority order.
/// [resolver] identifies the source (e.g. "invidious:https://inv.example.com"
/// or "youtube_explode/androidVr").
class StreamCandidate {
  final String url;
  final String resolver;

  const StreamCandidate(this.url, this.resolver);

  /// Invidious/Piped/Personal-Invidious streams are AAC-LC in MP4. cobalt
  /// tunnels an MP3 transcode, so it loses a near-tie on audio quality.
  bool get prefersAac => !resolver.contains('cobalt');
}

/// One debounced search owns its own HTTP client so replacing the query can
/// close in-flight requests instead of leaving old connections running.
class SearchSession {
  SearchSession._(this.client);

  final http.Client client;
  bool _closed = false;

  bool get isCancelled => _closed;

  void cancel() {
    if (_closed) return;
    _closed = true;
    client.close();
  }

  void close() => cancel();
}

/// Live YouTube/SoundCloud metadata and **proxy-only** stream resolution.
///
/// Stream candidates come from tiers 0-3 only: personal, Invidious, Piped and
/// cobalt. Direct YouTube/SoundCloud CDN URLs are rejected by
/// [assertNotDirectYouTube]. Parsed metadata is cached in memory; resolved
/// URLs are never written to disk.
class ExtractorService {
  ExtractorService({
    http.Client? client,
    this.quality = AudioQuality.auto,
    ServerSecretStore? secretStore,
    this.firstBusyRetryDelay = kBusyRetryFirstDelay,
    this.secondBusyRetryDelay = kBusyRetrySecondDelay,
    this.candidateResolveBudget = kCandidateResolveBudget,
  })  : _client = client ?? http.Client(),
        _secrets = secretStore ?? const _KeychainServerSecretStore();

  final http.Client _client;
  final ServerSecretStore _secrets;
  AudioQuality quality;

  /// Injectable schedule for the busy-server retry flow (defaults 5s/15s).
  final Duration firstBusyRetryDelay;
  final Duration secondBusyRetryDelay;

  /// Injectable ceiling for collecting all proxy-tier candidates.
  final Duration candidateResolveBudget;

  /// Optional manual SoundCloud client ID, used for search/metadata only.
  String soundCloudClientId = '';

  static const Duration _cacheTtl = Duration(hours: 1);
  static const Duration _streamTtl = Duration(minutes: 8);
  static const Duration personalServerCooldown = Duration(minutes: 2);

  /// Every resolved stream is range-probed in parallel before playback. The
  /// budget is deliberately short: an unresponsive proxy must never delay the
  /// first frame, and a responsive one wins on measured time-to-first-byte.
  static const Duration _streamProbeTimeout = Duration(seconds: 2);
  static const Duration _candidateRankBudget = Duration(milliseconds: 1200);
  static const _soundCloudClientIdKey = 'kernl_soundcloud_client_id';
  static const _qualityKey = 'kernl_audio_quality';
  static const _bestInstanceKey = 'kernl_best_instance';

  /// Metadata only (url + type). API keys live in Keychain/SecureStorage.
  static const _personalServersKey = 'kernl_personal_servers';
  static const _personalApiKeyPrefix = 'kernl.personal.server.api_key.';

  static const Set<String> personalServerTypes = <String>{
    'invidious',
    'piped',
    'cobalt',
  };

  /// Personal servers added by the user in Settings. Tried first (tier 0) and
  /// never removed by discovery — failures only apply a short cooldown.
  final List<PersonalServer> _personalServers = <PersonalServer>[];
  final Map<String, DateTime> _personalCooldowns = <String, DateTime>{};

  static const List<String> _fallbackInstances = [
    'https://yt.chocolatemoo53.com',
    'https://inv.nadeko.net',
    'https://invidious.nerdvpn.de',
  ];

  /// Public cobalt seeds. Auth-requiring instances are excluded at runtime.
  static const List<String> _cobaltServers = [
    'https://cobaltapi.cjs.nz',
    'https://api.cobalt.liubquanti.click',
    'https://rue-cobalt.xenon.zone',
  ];
  int _cobaltCursor = 0;
  final Set<String> _cobaltAuthRequired = <String>{};

  List<String> _instances = List<String>.from(_fallbackInstances);
  DateTime? _instancesFetchedAt;
  String? _lastWorkingInstance;
  Future<void>? _instanceRefresh;

  String? _clientId;
  DateTime? _clientIdFetchedAt;

  /// Kept for source compatibility with the import service. Direct YouTube is
  /// no longer implemented: this flag always reports false and setting it has
  /// no effect. Proxy-only is the only mode.
  @Deprecated('Direct YouTube is disabled. Streams always use proxy tiers.')
  bool get directYouTubeFallback => false;

  @Deprecated('Direct YouTube is disabled. Streams always use proxy tiers.')
  set directYouTubeFallback(bool value) {
    // Intentionally ignored — no setting can re-enable direct YouTube.
  }

  final Map<String, _CachedUrl> _streamCache = <String, _CachedUrl>{};
  final Map<String, _CachedCandidates> _candidateCache =
      <String, _CachedCandidates>{};
  final Map<String, Future<List<StreamCandidate>>> _inFlight =
      <String, Future<List<StreamCandidate>>>{};

  final StreamController<BusyRetryStatus> _busyRetryController =
      StreamController<BusyRetryStatus>.broadcast();
  BusyRetryStatus? _lastBusyRetryStatus;
  int _busyRetryGeneration = 0;

  /// Tracks Invidious instance health (latency + failures) in memory.
  final Map<String, InstanceHealth> _instanceHealth =
      <String, InstanceHealth>{};

  /// Per-stage timing log for debugging playback start latency (visible in
  /// release builds via debugPrint).
  final List<_TimingEntry> _timings = <_TimingEntry>[];
  static const int _maxTimings = 200;

  void _recordTiming(String stage, Duration elapsed, {String? resolver}) {
    _timings.add(_TimingEntry(stage, elapsed, resolver: resolver));
    if (_timings.length > _maxTimings) _timings.removeAt(0);
    if (kDebugMode) {
      debugPrint(
        'KERNL_TIMING $stage ${elapsed.inMilliseconds}ms'
        '${resolver != null ? ' [$resolver]' : ''}',
      );
    }
  }

  /// Call at the start of a timed stage; returns a stopwatch.
  Stopwatch _startTimer() => Stopwatch()..start();

  /// Starts an isolated, cancellable search session. Cancel it when the user
  /// changes the query so stale HTTP requests are closed immediately.
  SearchSession beginSearch() => SearchSession._(http.Client());

  /// Kicks off Invidious discovery at startup. The first search waits only a
  /// short time for this, so it can use healthy hosts without a long freeze.
  void startInstanceDiscovery() => unawaited(_refreshInstances());

  Future<void> loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    soundCloudClientId = prefs.getString(_soundCloudClientIdKey) ?? '';
    final qualityName = prefs.getString(_qualityKey);
    quality = AudioQuality.values.firstWhere(
      (value) => value.name == qualityName,
      orElse: () => AudioQuality.auto,
    );
    _lastWorkingInstance = prefs.getString(_bestInstanceKey);
    await _loadPersonalServers(prefs);
  }

  Future<void> saveSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_soundCloudClientIdKey, soundCloudClientId.trim());
    await prefs.setString(_qualityKey, quality.name);
    if (_lastWorkingInstance != null) {
      await prefs.setString(_bestInstanceKey, _lastWorkingInstance!);
    }
    await _savePersonalServers(prefs);
  }

  /// Persists only non-sensitive metadata. API keys go to Keychain instead.
  Future<void> _savePersonalServers(SharedPreferences prefs) async {
    final json = _personalServers
        .map((s) => <String, dynamic>{'url': s.url, 'type': s.type})
        .toList();
    await prefs.setString(_personalServersKey, jsonEncode(json));
  }

  /// Persists the fastest working Invidious instance so it's tried first
  /// on the next launch.
  Future<void> _persistBestInstance() async {
    if (_lastWorkingInstance == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_bestInstanceKey, _lastWorkingInstance!);
    } catch (_) {
      // SharedPreferences not available in test environment.
    }
  }

  /// Loads server metadata from SharedPreferences and API keys from Keychain.
  Future<void> _loadPersonalServers(SharedPreferences prefs) async {
    final json = prefs.getString(_personalServersKey);
    if (json == null) return;
    try {
      final decoded = jsonDecode(json) as List<dynamic>;
      final loaded = <PersonalServer>[];
      for (final entry in decoded) {
        if (entry is! Map) continue;
        final url = entry['url']?.toString() ?? '';
        final type = entry['type']?.toString() ?? '';
        if (url.isEmpty || !personalServerTypes.contains(type)) continue;
        final key = await _secrets.read(_secretKey(url));
        loaded.add(PersonalServer(
          url: url,
          type: type,
          apiKey: (key == null || key.isEmpty) ? null : key,
        ));
      }
      _personalServers
        ..clear()
        ..addAll(loaded);
    } catch (_) {
      // Ignore corrupt personal server data.
    }
  }

  String _secretKey(String url) =>
      '$_personalApiKeyPrefix${Uri.encodeComponent(url)}';

  PersonalServer _normalizePersonalServer(PersonalServer server) {
    var url = server.url.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.host.isEmpty ||
        (uri.scheme != 'https' && uri.scheme != 'http')) {
      throw const ExtractionException(
        'Enter an absolute http(s) server URL, e.g. https://inv.example.com.',
      );
    }
    final type = server.type.trim().toLowerCase();
    if (!personalServerTypes.contains(type)) {
      throw const ExtractionException(
        'Server type must be invidious, piped or cobalt.',
      );
    }
    final key = server.apiKey?.trim();
    return PersonalServer(
      url: url,
      type: type,
      apiKey: (key == null || key.isEmpty) ? null : key,
    );
  }

  /// Probes a personal server before accepting it. Auth-required servers and
  /// unreachable/wrong-type endpoints are rejected.
  Future<void> probePersonalServer(PersonalServer input) async {
    final server = _normalizePersonalServer(input);
    final headers = _serverHeaders(server.type, server.apiKey);
    final uri = Uri.parse(server.url);

    if (server.type == 'cobalt') {
      final response = await _sendNoRedirect(
        http.Request(
            'POST', uri.replace(path: '/', query: null, fragment: null))
          ..headers.addAll(<String, String>{
            ...headers,
            'Content-Type': 'application/json',
          })
          ..body = jsonEncode(buildCobaltPayload(
            'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
          )),
        allowRedirect: (next) => _isCobaltRedirectTarget(uri, next),
      );
      final body = await response.stream.bytesToString();
      _throwIfAuthRequired(response.statusCode, body, server.url);
      if (response.statusCode == 200) {
        final data = jsonDecode(body) as Map<String, dynamic>;
        final stream = data['url']?.toString() ?? '';
        if (stream.isEmpty) {
          throw const ExtractionException('cobalt probe returned no URL.');
        }
        assertNotDirectYouTube(Uri.parse(stream));
        return;
      }
      // 400/422 means the API answered but rejected the probe URL: still a
      // valid, reachable cobalt server.
      if (response.statusCode == 400 || response.statusCode == 422) return;
      throw ExtractionException(
        'cobalt probe failed (HTTP ${response.statusCode})',
      );
    }

    final endpoints = server.type == 'invidious'
        ? <String>['/api/v1/instance']
        : <String>[
            '/api/v1/search?q=kernl&filter=videos',
            '/search?q=kernl&filter=videos',
          ];
    ExtractionException? lastError;
    for (final path in endpoints) {
      try {
        final response = await _client
            .get(
              uri.replace(path: path, query: null, fragment: null),
              headers: headers,
            )
            .timeout(const Duration(seconds: 6));
        final body = response.body;
        _throwIfAuthRequired(response.statusCode, body, server.url);
        if (response.statusCode == 200) return;
        lastError = ExtractionException(
          '${server.type} probe failed (HTTP ${response.statusCode})',
        );
      } on ExtractionException {
        rethrow;
      } catch (e) {
        lastError = ExtractionException('${server.type} probe failed: $e');
      }
    }
    throw lastError ??
        ExtractionException('${server.type} probe failed at ${server.url}');
  }

  /// Adds a personal server (Invidious/Piped/cobalt). Returns false if a
  /// server with the same URL already exists. Failing probes throw and never
  /// persist the server or its key.
  Future<bool> addPersonalServer(
    PersonalServer server, {
    bool validate = true,
  }) async {
    final normalized = _normalizePersonalServer(server);
    if (_personalServers.any((s) => s.url == normalized.url)) return false;
    if (validate) await probePersonalServer(normalized);

    final key = normalized.apiKey;
    if (key != null) {
      await _secrets.write(_secretKey(normalized.url), key);
    } else {
      await _secrets.delete(_secretKey(normalized.url));
    }
    _personalServers.add(normalized);
    _personalCooldowns.remove(normalized.url);
    await _savePersonalServers(await SharedPreferences.getInstance());
    return true;
  }

  /// Removes a personal server by URL and deletes its keychain entry.
  Future<void> removePersonalServer(String url) async {
    final removed = _personalServers.where((s) => s.url == url).toList();
    _personalServers.removeWhere((s) => s.url == url);
    _personalCooldowns.remove(url);
    for (final server in removed) {
      await _secrets.delete(_secretKey(server.url));
    }
    await _savePersonalServers(await SharedPreferences.getInstance());
  }

  /// Returns all personal servers (including ones in cooldown).
  List<PersonalServer> get personalServers =>
      List.unmodifiable(_personalServers);

  /// Exposed for diagnostics/tests: personal servers are never removed here.
  Map<String, DateTime> get personalServerCooldowns =>
      Map.unmodifiable(_personalCooldowns);

  Set<String> get excludedCobaltServers =>
      Set<String>.unmodifiable(_cobaltAuthRequired);

  bool isPersonalServerCoolingDown(String url) {
    final until = _personalCooldowns[url];
    return until != null && DateTime.now().isBefore(until);
  }

  /// Observable "All servers are busy. Retrying…" status for the UI.
  Stream<BusyRetryStatus> get busyRetryStatus => _busyRetryController.stream;

  BusyRetryStatus? get lastBusyRetryStatus => _lastBusyRetryStatus;

  void setQuality(AudioQuality value) {
    if (quality == value) return;
    quality = value;
    _streamCache.clear();
  }

  //--------------------------------------------------------------------------
  // Discovery
  //--------------------------------------------------------------------------

  Future<List<String>> _instancesNow() async {
    final now = DateTime.now();
    if (_instancesFetchedAt != null &&
        now.difference(_instancesFetchedAt!) < _cacheTtl &&
        _instances.isNotEmpty) {
      return _instances;
    }

    // Discovery is started at app startup. If the user searches before it
    // finishes, wait briefly so we do not burn time on dead fallback hosts.
    final pending = _instanceRefresh;
    if (pending != null) {
      await pending.timeout(
        const Duration(seconds: 3),
        onTimeout: () {},
      );
      if (_instances.isNotEmpty) return _instances;
    } else {
      await _refreshInstances().timeout(
        const Duration(seconds: 3),
        onTimeout: () {},
      );
    }
    return _instances;
  }

  Future<void> _refreshInstances() async {
    final pending = _instanceRefresh;
    if (pending != null) return pending;
    final completer = Completer<void>();
    _instanceRefresh = completer.future;
    final now = DateTime.now();
    try {
      final response = await _client
          .get(
            Uri.parse('https://api.invidious.io/instances.json?sort_by=health'),
            headers: _youtubeHeaders(),
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode == 200) {
        final live = parseInstanceHealth(response.body);
        if (live.isNotEmpty) {
          _instances = live.take(8).toList();
          _instancesFetchedAt = now;
          return;
        }
      }
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('KERNL_INSTANCES failed: $e\n$st');
      }
      // Fall through to the last known-good instances.
    } finally {
      // Avoid a registry request on every typed character when it is down.
      _instancesFetchedAt = now;
      completer.complete();
      _instanceRefresh = null;
    }
  }

  Future<T> _withInstance<T>(
    Future<T> Function(String base) action, {
    SearchSession? session,
    int maxInstances = 4,
  }) async {
    if (session?.isCancelled ?? false) throw const SearchCancelled();
    final instances = <String>[
      if (_lastWorkingInstance != null) _lastWorkingInstance!,
      ...(await _instancesNow()).where((base) => base != _lastWorkingInstance),
    ];
    Exception? lastError;
    // Never try every dead instance in sequence — that costs minutes.
    for (final base in instances.take(maxInstances)) {
      if (session?.isCancelled ?? false) throw const SearchCancelled();
      try {
        final result = await action(base);
        if (session?.isCancelled ?? false) throw const SearchCancelled();
        _lastWorkingInstance = base;
        unawaited(_persistBestInstance());
        return result;
      } catch (e) {
        if (e is SearchCancelled) rethrow;
        lastError = e is Exception ? e : Exception(e.toString());
      }
    }
    throw lastError ??
        const ExtractionException('No working YouTube instance is available.');
  }

  //--------------------------------------------------------------------------
  // Public instance-health accessors (used by the import service)
  //--------------------------------------------------------------------------

  List<String> get instances => List.unmodifiable(_instances);

  String? get lastWorkingInstance => _lastWorkingInstance;

  Map<String, InstanceHealth> get instanceHealth =>
      Map.unmodifiable(_instanceHealth);

  /// Public wrapper around [_instancesNow] so the import service can discover
  /// healthy Invidious instances without duplicating logic.
  Future<List<String>> instancesNow() async => _instancesNow();

  /// Resolves a YouTube playlist via Invidious, racing healthy instances.
  /// Returns raw track maps (videoId, title, artist, durationSeconds).
  /// [page] is the Invidious page number (1-based) for pagination.
  Future<List<Map<String, dynamic>>> resolveYouTubePlaylist(
    String playlistId, {
    int page = 1,
  }) async {
    final stopwatch = _startTimer();
    final ordered = <String>[
      if (_lastWorkingInstance != null) _lastWorkingInstance!,
      ...(await _instancesNow()).where((base) => base != _lastWorkingInstance),
    ].take(4).toList();

    if (ordered.isEmpty) {
      throw const ExtractionException(
        'No working YouTube instance is available.',
      );
    }

    // Wave 1: race 2 healthiest instances in parallel.
    final wave1 = ordered.take(2).toList();
    final wave1Results = await _raceInvidiousPlaylistItems(
      wave1,
      playlistId,
      page,
      stopwatch,
    );
    if (wave1Results.isNotEmpty) return wave1Results;

    // Wave 2: race next 2 instances if wave 1 had no successes.
    final wave2 = ordered.skip(2).take(2).toList();
    if (wave2.isNotEmpty) {
      final wave2Results = await _raceInvidiousPlaylistItems(
        wave2,
        playlistId,
        page,
        stopwatch,
      );
      if (wave2Results.isNotEmpty) return wave2Results;
    }

    throw const ExtractionException(
      'No working Invidious instance could resolve this playlist.',
    );
  }

  /// Fires all [instances] concurrently against Invidious /api/v1/playlists.
  Future<List<Map<String, dynamic>>> _raceInvidiousPlaylistItems(
    List<String> instances,
    String playlistId,
    int page,
    Stopwatch stopwatch,
  ) async {
    final results = <List<Map<String, dynamic>>?>[];
    await Future.wait(instances.map((base) async {
      final health = _instanceHealth[base] ?? InstanceHealth();
      _instanceHealth[base] = health;
      if (health.failureUntil != null &&
          DateTime.now().isBefore(health.failureUntil!)) {
        results.add(null);
        return;
      }
      try {
        final response = await _client
            .get(
              Uri.parse(
                '$base/api/v1/playlists/$playlistId?page=$page',
              ),
              headers: _youtubeHeaders(),
            )
            .timeout(const Duration(seconds: 5));
        if (response.statusCode != 200) {
          throw ExtractionException(
            'Invidious playlist failed (HTTP ${response.statusCode})',
          );
        }
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final videos = (data['videos'] ?? <dynamic>[]) as List<dynamic>;
        final items = <Map<String, dynamic>>[];
        for (final v in videos) {
          if (v is! Map) continue;
          items.add({
            'videoId': v['videoId'] ?? '',
            'title': v['title'] ?? '',
            'author': v['author'] ?? 'Unknown artist',
            'durationSeconds': _asInt(v['lengthSeconds']),
          });
        }
        health.successes++;
        health.lastLatency = stopwatch.elapsed;
        health.failureUntil = null;
        _lastWorkingInstance = base;
        unawaited(_persistBestInstance());
        results.add(items);
      } catch (e) {
        health.failures++;
        if (health.failures >= 2) {
          health.failureUntil = DateTime.now().add(const Duration(minutes: 10));
        }
        results.add(null);
      }
    }));
    return results.whereType<List<Map<String, dynamic>>>().first;
  }

  Future<String> _clientIdNow(
      {http.Client? client, SearchSession? session}) async {
    if (session?.isCancelled ?? false) throw const SearchCancelled();
    final active = client ?? _client;
    final manual = soundCloudClientId.trim();
    if (manual.isNotEmpty) return manual;

    final now = DateTime.now();
    if (_clientId != null &&
        _clientIdFetchedAt != null &&
        now.difference(_clientIdFetchedAt!) < _cacheTtl) {
      return _clientId!;
    }

    final home = await active
        .get(Uri.parse('https://soundcloud.com/'),
            headers: _soundCloudHeaders())
        .timeout(const Duration(seconds: 12));
    if (session?.isCancelled ?? false) throw const SearchCancelled();
    if (home.statusCode == 200) {
      final assets = RegExp(
        r'https://a-v2\.sndcdn\.com/assets/[A-Za-z0-9._-]+\.js',
      ).allMatches(home.body).map((m) => m.group(0)!).toList();

      final found = await Future.wait(
        assets.take(12).map((asset) async {
          if (session?.isCancelled ?? false) return null;
          try {
            final js = await active
                .get(Uri.parse(asset), headers: _soundCloudHeaders())
                .timeout(const Duration(seconds: 8));
            if (session?.isCancelled ?? false) return null;
            if (js.statusCode != 200) return null;
            return RegExp(r'client_id.{0,12}?([A-Za-z0-9]{32})')
                .firstMatch(js.body)
                ?.group(1);
          } catch (e, st) {
            if (kDebugMode) {
              debugPrint('KERNL_CLIENT_ID asset failed: $e\n$st');
            }
            return null;
          }
        }),
      );
      if (session?.isCancelled ?? false) throw const SearchCancelled();
      for (final id in found) {
        if (id == null || id.isEmpty) continue;
        _clientId = id;
        _clientIdFetchedAt = now;
        return id;
      }
    }
    throw const ExtractionException(
      'Could not auto-detect a SoundCloud client ID. '
      'Paste a current one in Settings.',
    );
  }

  void invalidateClientId() {
    if (soundCloudClientId.trim().isEmpty) {
      _clientId = null;
      _clientIdFetchedAt = null;
    }
  }

  /// Resolves a SoundCloud playlist via the public API (no key needed).
  /// Returns playlist metadata + raw track maps.
  Future<Map<String, dynamic>> resolveSoundCloudPlaylist(
      String playlistUrl) async {
    final id = await _clientIdNow();
    final resolveUri = Uri.parse(
        'https://api-v2.soundcloud.com/resolve?url=$playlistUrl&client_id=$id');
    final resolveResponse = await _client
        .get(resolveUri, headers: _soundCloudHeaders())
        .timeout(const Duration(seconds: 8));
    if (resolveResponse.statusCode != 200) {
      throw const ExtractionException(
        'Could not resolve SoundCloud playlist URL.',
      );
    }
    final resolveData =
        jsonDecode(resolveResponse.body) as Map<String, dynamic>;
    final playlistId = resolveData['id'] ?? '';
    final playlistTitle = resolveData['title'] ?? 'SoundCloud Playlist';
    final playlistOwner = resolveData['user']?['username'] ?? '';
    final artworkUrl = resolveData['artwork_url'] ?? '';

    // Fetch tracks with pagination (max 50 per page... actually SoundCloud uses limit+offset)
    final tracks = <Map<String, dynamic>>[];
    var offset = 0;
    const limit = 100;
    while (true) {
      final tracksUri = Uri.parse(
          'https://api-v2.soundcloud.com/playlists/$playlistId/tracks?limit=$limit&offset=$offset&client_id=$id');
      final tracksResponse = await _client
          .get(tracksUri, headers: _soundCloudHeaders())
          .timeout(const Duration(seconds: 8));
      if (tracksResponse.statusCode != 200) break;
      final pageTracks = jsonDecode(tracksResponse.body) as List<dynamic>;
      if (pageTracks.isEmpty) break;
      for (final t in pageTracks) {
        if (t is! Map) continue;
        tracks.add({
          'id': t['id']?.toString() ?? '',
          'title': t['title'] ?? 'Untitled',
          'artist': t['user']?['username'] ?? 'Unknown artist',
          'durationSeconds': _asInt(t['duration']) ~/ 1000, // ms to seconds
          'permalinkUrl': t['permalink_url'] ?? '',
        });
      }
      offset += limit;
      if (pageTracks.length < limit) break;
      if (offset > 1000) break; // safety cap
    }

    return {
      'id': playlistId.toString(),
      'title': playlistTitle,
      'owner': playlistOwner,
      'artworkUrl': artworkUrl,
      'tracks': tracks,
    };
  }

  Future<http.Response> _soundCloudGet(
    Uri uri, {
    bool retry = true,
    http.Client? client,
    SearchSession? session,
  }) async {
    if (session?.isCancelled ?? false) throw const SearchCancelled();
    final active = client ?? _client;
    final id = await _clientIdNow(client: active, session: session);
    final withId = uri.replace(
      queryParameters: <String, dynamic>{
        ...uri.queryParameters,
        'client_id': id
      },
    );
    final response = await active
        .get(withId, headers: _soundCloudHeaders())
        .timeout(const Duration(seconds: 15));
    if (session?.isCancelled ?? false) throw const SearchCancelled();
    if ((response.statusCode == 401 || response.statusCode == 403) && retry) {
      invalidateClientId();
      return _soundCloudGet(
        uri,
        retry: false,
        client: active,
        session: session,
      );
    }
    return response;
  }

  //--------------------------------------------------------------------------
  // Public API
  //--------------------------------------------------------------------------

  Future<List<Track>> search(
    String query, {
    String source = 'all',
    SearchSession? session,
  }) async {
    final term = query.trim();
    if (term.isEmpty) return const <Track>[];
    if (session?.isCancelled ?? false) throw const SearchCancelled();

    final client = session?.client ?? _client;
    final futures = <Future<List<Track>>>[];
    // Search is YouTube-only. SoundCloud import parsing is still supported,
    // but it is no longer a discovery source in Search or DJ candidates.
    if (source == 'youtube' || source == 'all') {
      futures.add(_searchYouTube(term, client: client, session: session));
    }
    if (futures.isEmpty) return const <Track>[];

    final lists = await Future.wait(futures.map(_emptyOnFailure));
    if (session?.isCancelled ?? false) throw const SearchCancelled();
    return _dedupe(lists.expand((list) => list).toList());
  }

  Future<List<Track>> _emptyOnFailure(Future<List<Track>> request) async {
    try {
      return await request;
    } catch (e, st) {
      if (e is! SearchCancelled && kDebugMode) {
        debugPrint('KERNL_SEARCH source failed: $e\n$st');
      }
      return const <Track>[];
    }
  }

  Future<List<Track>> searchAll(String query, {SearchSession? session}) =>
      search(query, session: session);

  /// Single-source search: errors propagate so the UI can show them.
  /// Does NOT use _emptyOnFailure — that is only for combined 'all' searches.
  Future<List<Track>> searchYouTubeMusic(String query,
          {SearchSession? session}) =>
      _searchYouTube(query, session: session);
  Future<List<Track>> searchSoundCloud(String query,
          {SearchSession? session}) =>
      _searchSoundCloud(query, session: session);

  /// Resolves (and caches) the current audio URL. Expired URLs are refreshed
  /// once by the caller via [forceRefresh]. Returns the first candidate URL
  /// for backward compatibility; use [resolveStreamUrlCandidates] for the
  /// full prioritized list with per-candidate failure detection.
  Future<String> resolveStreamUrl(Track track,
      {bool forceRefresh = false}) async {
    final candidates =
        await _resolveCandidates(track, forceRefresh: forceRefresh);
    return candidates.first.url;
  }

  /// Returns all proxied stream candidates, ordered by measured response time:
  /// the first URL has already answered a bounded range probe and is therefore
  /// the fastest working stream for this track right now. Tier priority is
  /// still used while resolving; only the final playback order is re-ranked.
  /// The player tries candidates sequentially with a 6s ready timeout each.
  /// When all tiers fail, a [BusyServersException] is thrown immediately and
  /// the retry flow runs in the background so the first frame is never blocked.
  Future<List<StreamCandidate>> resolveStreamUrlCandidates(
    Track track, {
    bool forceRefresh = false,
  }) =>
      _resolveCandidates(track, forceRefresh: forceRefresh);

  Future<List<StreamCandidate>> _resolveCandidates(
    Track track, {
    bool forceRefresh = false,
  }) async {
    final key = '${track.source}|${track.id}';
    if (!forceRefresh) {
      final cached = _candidateCache[key];
      if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
        return cached.candidates;
      }
      final pending = _inFlight[key];
      if (pending != null) return pending;
    } else {
      _streamCache.remove(key);
      _candidateCache.remove(key);
    }

    final future = _resolveForTrack(track)
        .timeout(const Duration(seconds: 12))
        .then(_validatedCandidates)
        .then((accepted) => _rankCandidatesByFastest(accepted, track.source))
        .then((ranked) {
      _cacheCandidates(key, ranked);
      return ranked;
    }).whenComplete(() {
      // Must be void: returning Map.remove's Future would await this future.
      _inFlight.remove(key);
    });

    _inFlight[key] = future;
    return future;
  }

  Future<List<StreamCandidate>> _resolveForTrack(Track track) async {
    if (track.source == 'soundcloud') {
      // SoundCloud remains a search/metadata source only. Playable audio must
      // be routed through a YouTube equivalent served by a proxy tier.
      return _resolveSoundCloudViaProxy(track);
    }
    return _resolveProxiedStreams(track);
  }

  List<StreamCandidate> _validatedCandidates(List<StreamCandidate> candidates) {
    final accepted = <StreamCandidate>[];
    for (final candidate in candidates) {
      try {
        assertNotDirectYouTube(Uri.parse(candidate.url));
      } on DirectStreamException {
        continue;
      }
      accepted.add(candidate);
    }
    if (accepted.isEmpty) {
      throw const DirectStreamException(
        'Resolvers returned only non-proxied stream URLs.',
      );
    }
    return accepted;
  }

  /// Range-probes every resolved URL in parallel and puts the quickest working
  /// stream first. Failures and probes that miss the short budget sink to the
  /// back of the list, preserving tier order among unproven candidates. This
  /// method never throws: a slow/unreachable proxy must not block playback.
  Future<List<StreamCandidate>> _rankCandidatesByFastest(
    List<StreamCandidate> candidates,
    String source,
  ) async {
    if (candidates.length < 2) return candidates;

    final rankWatch = _startTimer();
    final latencies = List<Duration?>.filled(candidates.length, null);
    final probes = <Future<void>>[];
    for (var i = 0; i < candidates.length; i++) {
      final index = i;
      final candidate = candidates[index];
      final probeWatch = _startTimer();
      probes.add(
        verifyStreamUrl(
          candidate.url,
          source,
          timeout: _streamProbeTimeout,
        ).then((_) {
          latencies[index] = probeWatch.elapsed;
        }).catchError((Object _) {
          latencies[index] = null;
        }),
      );
    }

    // If every probe finishes early we rank on complete data. Otherwise use
    // whichever responses arrived inside the budget and keep the rest in tier
    // order behind them.
    await Future.any<void>(<Future<void>>[
      Future.wait(probes),
      Future<void>.delayed(_candidateRankBudget),
    ]);

    final ranked = List<StreamCandidate>.from(candidates);
    final order = List<int>.generate(candidates.length, (i) => i)
      ..sort((a, b) {
        final aLatency = latencies[a];
        final bLatency = latencies[b];
        if (aLatency == null && bLatency == null) return a.compareTo(b);
        if (aLatency == null) return 1;
        if (bLatency == null) return -1;
        final delta = aLatency.compareTo(bLatency);
        // Within 120ms (including an exact tie), prefer AAC over MP3.
        if ((aLatency - bLatency).abs().inMilliseconds <= 120) {
          final aQuality = candidates[a].prefersAac ? 1 : 0;
          final bQuality = candidates[b].prefersAac ? 1 : 0;
          if (aQuality != bQuality) return bQuality - aQuality;
        }
        return delta;
      });
    for (var i = 0; i < order.length; i++) {
      ranked[i] = candidates[order[i]];
    }

    if (ranked.first.url != candidates.first.url) {
      _recordTiming(
        'fastest_stream_selected',
        rankWatch.elapsed,
        resolver: ranked.first.resolver,
      );
    }
    return ranked;
  }

  void _cacheCandidates(String key, List<StreamCandidate> accepted) {
    final expires = DateTime.now().add(_streamTtl);
    _streamCache[key] = _CachedUrl(accepted.first.url, expires);
    _candidateCache[key] = _CachedCandidates(accepted, expires);
  }

  /// Observable busy-server flow: announce immediately, retry after 5s and
  /// again after 15s. Each attempt re-runs the tier chain; a successful result
  /// is cached so the next user tap starts immediately.
  ///
  /// This method is safe to call directly from UI/tests. It never awaits a
  /// delay inside [resolveStreamUrlCandidates] (that method starts this flow
  /// with `unawaited` and fails fast instead).
  Future<List<StreamCandidate>> retryWhenServersBusy(Track track) async {
    final generation = ++_busyRetryGeneration;
    final delays = <Duration>[firstBusyRetryDelay, secondBusyRetryDelay];
    _emitBusyStatus(
      BusyRetryStatus.busy(attempt: 0, nextRetryIn: delays.first),
    );

    for (var i = 0; i < delays.length; i++) {
      await Future<void>.delayed(delays[i]);
      if (generation != _busyRetryGeneration) {
        throw const BusyServersException('Busy retry superseded.');
      }
      _emitBusyStatus(BusyRetryStatus.busy(
        attempt: i + 1,
        nextRetryIn: i + 1 < delays.length ? delays[i + 1] : Duration.zero,
      ));
      try {
        final candidates = _validatedCandidates(
          await _resolveProxiedStreams(track, allowBusyFlow: false),
        );
        _cacheCandidates('${track.source}|${track.id}', candidates);
        _emitBusyStatus(BusyRetryStatus.resolved(candidates));
        return candidates;
      } on ExtractionException {
        // Try the next scheduled attempt.
      } catch (_) {
        // Likewise for unexpected transport errors.
      }
    }
    _emitBusyStatus(BusyRetryStatus.exhausted());
    throw const BusyServersException();
  }

  void _emitBusyStatus(BusyRetryStatus status) {
    _lastBusyRetryStatus = status;
    if (!_busyRetryController.isClosed) _busyRetryController.add(status);
  }

  Future<String> getStreamUrl(Track track) => resolveStreamUrl(track);

  /// Fire-and-forget background URL warm-up for the next queued song.
  Future<void> prefetchStreamUrl(Track track) async {
    try {
      await resolveStreamUrl(track);
    } catch (e, st) {
      if (kDebugMode) debugPrint('KERNL_PREFETCH skipped: $e\n$st');
      // Prefetch is an optimisation only.
    }
  }

  void invalidateStreamUrl(Track track) {
    final key = '${track.source}|${track.id}';
    _streamCache.remove(key);
    _candidateCache.remove(key);
    _inFlight.remove(key);
  }

  Future<List<Track>> getRelated(Track track, {int limit = 10}) async {
    if (track.source != 'youtube' || track.id.isEmpty || limit <= 0) {
      return const <Track>[];
    }

    try {
      final recommendations = await _withInstance((base) async {
        final response = await _client
            .get(
              Uri.parse(
                '$base/api/v1/videos/${Uri.encodeComponent(track.id)}',
              ),
              headers: _youtubeHeaders(),
            )
            .timeout(const Duration(seconds: 8));
        if (response.statusCode != 200) {
          throw ExtractionException(
            'YouTube recommendations failed (HTTP ${response.statusCode})',
          );
        }
        return parseYouTubeRecommendations(response.body);
      }, maxInstances: 2);

      final tracks = recommendations
          .map(_trackFromYouTubeRecommendation)
          .whereType<Track>()
          .where(
              (candidate) => candidate.id != track.id && isSongTrack(candidate))
          .take(limit)
          .toList();
      if (tracks.isNotEmpty) return tracks;
    } catch (_) {
      // Fall back to an artist catalog search when recommendations are absent.
    }

    return getSameArtist(track, limit: limit);
  }

  Future<List<Track>> getRelatedItems(Track track, {int limit = 10}) =>
      getRelated(track, limit: limit);

  Track? _trackFromYouTubeRecommendation(Map<String, dynamic> item) {
    final id = (item['videoId'] ?? '').toString();
    if (id.isEmpty) return null;
    final thumbnails = item['videoThumbnails'];
    final thumbnail = thumbnails is List && thumbnails.isNotEmpty
        ? (thumbnails.last is Map ? thumbnails.last['url']?.toString() : null)
        : null;
    return Track(
      id: id,
      source: 'youtube',
      title: (item['title'] ?? 'Untitled').toString(),
      artist:
          (item['author'] ?? item['authorName'] ?? 'Unknown artist').toString(),
      artistId: (item['authorId'] ?? '').toString(),
      artworkUrl: (thumbnail == null || thumbnail.isEmpty)
          ? 'https://i.ytimg.com/vi/$id/hqdefault.jpg'
          : thumbnail,
      duration: Duration(seconds: _asInt(item['lengthSeconds'])),
    );
  }

  Future<List<YouTubePlaylistRecommendation>> searchYouTubePlaylists(
    String query, {
    int limit = 8,
  }) async {
    final term = query.trim();
    if (term.isEmpty || limit <= 0) {
      return const <YouTubePlaylistRecommendation>[];
    }
    return _withInstance((base) async {
      final uri = Uri.parse('$base/api/v1/search').replace(
        queryParameters: <String, String>{
          'q': term,
          'type': 'playlist',
        },
      );
      final response = await _client
          .get(uri, headers: _youtubeHeaders())
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        throw ExtractionException(
          'YouTube playlist search failed (HTTP ${response.statusCode})',
        );
      }
      return parseYouTubePlaylists(response.body).take(limit).toList();
    }, maxInstances: 2);
  }

  Future<List<Track>> getSameArtist(Track track, {int limit = 10}) async {
    final results = await search(track.artist, source: 'youtube');
    return results
        .where((t) => t.id != track.id && isSongTrack(t))
        .take(limit)
        .toList();
  }

  /// Songs-only filter used by Search, autoplay and artist pages.
  ///
  /// Music videos are deliberately excluded from the Songs tab: "official
  /// video", VEVO uploads, live performances and shorts stay in Videos.
  bool isSongTrack(Track track) {
    final title = track.title.toLowerCase();
    const videoMarkers = [
      'official video',
      'official music video',
      'music video',
      'm/v',
      'mv ',
      'vevo',
      'live at',
      'live from',
      'live session',
      'live performance',
      'acoustic session',
      'performance video',
      'dance practice',
      'karaoke',
      'cover by',
      'trailer',
      'teaser',
      'tutorial',
      'podcast',
      'interview',
      'reaction',
      'review',
      'shorts',
      'vlog',
      'commentary',
      'behind the scenes',
      'making of',
      'storytime',
      'clip',
    ];
    if (videoMarkers.any(title.contains)) return false;
    const audioHints = [
      'official audio',
      'audio',
      'lyrics',
      'lyric',
      'full song',
      'single',
    ];
    if (audioHints.any(title.contains)) return true;
    return track.duration >= const Duration(seconds: 45) &&
        track.duration <= const Duration(minutes: 15);
  }

  /// Artist page data from Invidious channel endpoints.
  Future<Map<String, dynamic>> fetchArtist(String channelId) async {
    final id = channelId.trim();
    if (id.isEmpty) {
      throw const ExtractionException('Missing artist channel ID.');
    }
    return _withInstance((base) async {
      final response = await _client
          .get(
            Uri.parse('$base/api/v1/channels/${Uri.encodeComponent(id)}'),
            headers: _youtubeHeaders(),
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        throw ExtractionException(
          'Artist lookup failed (HTTP ${response.statusCode})',
        );
      }
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final thumbnails = data['authorThumbnails'];
      final banners = data['authorBanners'];
      return <String, dynamic>{
        'id': id,
        'name': (data['author'] ?? data['name'] ?? 'Unknown artist').toString(),
        'avatarUrl': _lastThumbnailUrl(thumbnails),
        'bannerUrl': _lastThumbnailUrl(banners),
        'subscribers': _asInt(data['subCount']),
      };
    }, maxInstances: 3);
  }

  /// Songs uploaded by an artist, filtered with the same Songs rules as
  /// Search so videos and shorts never appear in the track list.
  Future<List<Track>> fetchArtistTracks(
    String channelId, {
    int limit = 40,
  }) async {
    final id = channelId.trim();
    if (id.isEmpty) return const <Track>[];
    return _withInstance((base) async {
      final response = await _client
          .get(
            Uri.parse(
              '$base/api/v1/channels/${Uri.encodeComponent(id)}/videos',
            ),
            headers: _youtubeHeaders(),
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        throw ExtractionException(
          'Artist uploads failed (HTTP ${response.statusCode})',
        );
      }
      final decoded = jsonDecode(response.body);
      final items = decoded is List<dynamic> ? decoded : const <dynamic>[];
      return items
          .whereType<Map>()
          .map((item) {
            final videoId = (item['videoId'] ?? '').toString();
            if (videoId.isEmpty) return null;
            return Track(
              id: videoId,
              source: 'youtube',
              title: (item['title'] ?? 'Untitled').toString(),
              artist: (item['author'] ?? item['authorName'] ?? 'Unknown artist')
                  .toString(),
              artistId: id,
              artworkUrl: 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg',
              duration: Duration(seconds: _asInt(item['lengthSeconds'])),
            );
          })
          .whereType<Track>()
          .where(isSongTrack)
          .take(limit)
          .toList();
    }, maxInstances: 3);
  }

  /// Resolves a channel ID from a track whose metadata had none.
  Future<String?> resolveArtistId(String name) async {
    final term = name.trim();
    if (term.isEmpty) return null;
    try {
      final results = await _searchYouTube(term, maxInstances: 2);
      for (final track in results) {
        if (track.artistId.isNotEmpty &&
            _artistNamesMatch(track.artist, term)) {
          return track.artistId;
        }
      }
    } catch (_) {
      // Fall through to the channel endpoint below.
    }
    try {
      return await _withInstance((base) async {
        final response = await _client
            .get(
              Uri.parse(
                '$base/api/v1/search?q=${Uri.encodeComponent(term)}&type=channel',
              ),
              headers: _youtubeHeaders(),
            )
            .timeout(const Duration(seconds: 8));
        if (response.statusCode != 200) return null;
        final decoded = jsonDecode(response.body);
        final items = decoded is List<dynamic> ? decoded : const <dynamic>[];
        for (final item in items.whereType<Map>()) {
          final id = (item['authorId'] ?? item['channelId'] ?? '').toString();
          final author = (item['authorName'] ?? item['name'] ?? '').toString();
          if (id.isNotEmpty && _artistNamesMatch(author, term)) return id;
        }
        return null;
      }, maxInstances: 2);
    } catch (_) {
      return null;
    }
  }

  bool _artistNamesMatch(String a, String b) {
    String norm(String value) =>
        value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
    final first = norm(a);
    final second = norm(b);
    return first.contains(second) || second.contains(first);
  }

  String _lastThumbnailUrl(dynamic value) {
    if (value is! List<dynamic> || value.isEmpty) return '';
    final last = value.last;
    if (last is! Map) return '';
    return (last['url'] ?? '').toString();
  }

  //--------------------------------------------------------------------------
  // YouTube
  //--------------------------------------------------------------------------

  Future<List<Track>> _searchYouTube(
    String query, {
    http.Client? client,
    SearchSession? session,
    int maxInstances = 2,
  }) async {
    final active = client ?? _client;
    try {
      return await _withInstance((base) async {
        if (session?.isCancelled ?? false) throw const SearchCancelled();
        final uri = Uri.parse(
          '$base/api/v1/search?q=${Uri.encodeComponent(query)}&type=video',
        );
        final response = await active
            .get(uri, headers: _youtubeHeaders())
            .timeout(const Duration(seconds: 10));
        if (session?.isCancelled ?? false) throw const SearchCancelled();
        if (response.statusCode != 200) {
          throw ExtractionException(
            'YouTube search failed (HTTP ${response.statusCode})',
          );
        }
        final items = parseYouTubeSearch(response.body);
        final tracks = items
            .map((item) {
              final id = item['videoId'] ?? '';
              if (id.isEmpty) return null;
              return Track(
                id: id,
                source: 'youtube',
                title: item['title'] ?? 'Untitled',
                artist: item['author'] ?? 'Unknown artist',
                artistId: (item['authorId'] ?? '').toString(),
                artworkUrl: 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
                duration: Duration(seconds: item['lengthSeconds'] ?? 0),
              );
            })
            .whereType<Track>()
            .toList();
        if (tracks.isEmpty) throw const _EmptyYouTubeSearchResult();
        return tracks;
      }, session: session, maxInstances: maxInstances);
    } on _EmptyYouTubeSearchResult {
      return const <Track>[];
    }
  }

  /// Proxy-only tier chain, all tiers started together so the fastest working
  /// stream can be selected:
  ///   Tier 0: personal servers (2-minute cooldown on failure, never removed)
  ///   Tier 1: Invidious (race four healthiest instances)
  ///   Tier 2: Piped (race up to two instances)
  ///   Tier 3: cobalt (rotating seeds, auth-required instances excluded)
  ///
  /// Results are kept in tier order; [_rankCandidatesByFastest] later reorders
  /// them by measured response time. There is no direct youtube_explode/CDN
  /// fallback and every accepted candidate passes [assertNotDirectYouTube].
  Future<List<StreamCandidate>> _resolveProxiedStreams(
    Track track, {
    bool allowBusyFlow = true,
  }) async {
    final stopwatch = _startTimer();
    final tiers = List<List<StreamCandidate>>.generate(
      4,
      (_) => <StreamCandidate>[],
    );
    final tierFutures = <Future<void>>[];

    // --- Tier 0: personal servers (started first; never removed on failure) ---
    final personal = _personalServers
        .where((s) => !isPersonalServerCoolingDown(s.url))
        .toList();
    if (personal.isNotEmpty) {
      tierFutures.add(
        Future.wait(personal.map((server) async {
          try {
            return _accept(
              await _resolvePersonal(server, track, stopwatch)
                  .timeout(const Duration(seconds: 6)),
              'personal:${server.type}:${server.url}',
              'personal_resolve',
              stopwatch,
            );
          } catch (e) {
            _personalCooldowns[server.url] =
                DateTime.now().add(personalServerCooldown);
            return null;
          }
        })).then((results) {
          tiers[0].addAll(results.whereType<StreamCandidate>());
        }),
      );
    }

    // Instance discovery is shared by the Invidious and Piped tiers. Completing
    // it into a future lets both tiers start alongside personal/cobalt instead
    // of serialising behind a slow registry request.
    final orderedInstances = Completer<List<String>>();
    unawaited(
      _instancesNow().then((instances) {
        final ordered = <String>[
          if (_lastWorkingInstance != null) _lastWorkingInstance!,
          ...instances.where((base) => base != _lastWorkingInstance),
        ].take(6).toList();
        if (!orderedInstances.isCompleted) orderedInstances.complete(ordered);
      }).catchError((Object _) {
        if (!orderedInstances.isCompleted) {
          orderedInstances.complete(<String>[]);
        }
      }),
    );

    tierFutures.add(
      orderedInstances.future.then((ordered) {
        final bases = ordered.take(4).toList();
        if (bases.isEmpty) return Future<void>.value();
        return _raceInvidiousInstances(bases, track, stopwatch).then((found) {
          tiers[1].addAll(found);
        });
      }).catchError((Object e, StackTrace st) {
        if (kDebugMode) debugPrint('KERNL_INVIDIOUS_TIER failed: $e\n$st');
      }),
    );

    tierFutures.add(
      orderedInstances.future.then((ordered) {
        final bases = ordered.skip(4).take(2).toList();
        if (bases.isEmpty) return Future<void>.value();
        return _racePipedInstances(bases, track, stopwatch).then((found) {
          tiers[2].addAll(found);
        });
      }).catchError((Object e, StackTrace st) {
        if (kDebugMode) debugPrint('KERNL_PIPED_TIER failed: $e\n$st');
      }),
    );

    // --- Tier 3: rotating cobalt seeds ---
    tierFutures.add(
      _resolveCobaltRotating(track, stopwatch).then((candidate) {
        tiers[3].add(candidate);
      }).catchError((Object e, StackTrace st) {
        _recordTiming('cobalt_fail', stopwatch.elapsed, resolver: 'cobalt');
        if (kDebugMode) debugPrint('KERNL_COBALT_FAILED: $e\n$st');
      }),
    );

    // Keep the cold path bounded: a dead tier must not delay a working one.
    await Future.any<void>(<Future<void>>[
      Future.wait(tierFutures),
      Future<void>.delayed(candidateResolveBudget),
    ]);

    final candidates = tiers.expand((tier) => tier).toList();
    _recordTiming(
      'tiers_resolved',
      stopwatch.elapsed,
      resolver: '${candidates.length} candidate(s)',
    );

    if (candidates.isEmpty) {
      if (allowBusyFlow) {
        // Fire-and-forget: never hold up playback's first frame on 5s/15s waits.
        unawaited(retryWhenServersBusy(track).catchError(
          (Object _) => <StreamCandidate>[],
        ));
      }
      throw const BusyServersException();
    }
    return candidates;
  }

  StreamCandidate _accept(
    String url,
    String resolver,
    String stage,
    Stopwatch stopwatch,
  ) {
    assertNotDirectYouTube(Uri.parse(url));
    _recordTiming(stage, stopwatch.elapsed, resolver: resolver);
    return StreamCandidate(url, resolver);
  }

  void _probeInBackground(String url, String source) {
    unawaited(
        verifyStreamUrl(url, source).catchError((Object e, StackTrace st) {
      if (kDebugMode) debugPrint('KERNL_STREAM background probe: $e\n$st');
    }));
  }

  /// SoundCloud stays search/metadata-only. Playback uses the closest YouTube
  /// equivalent resolved through the same proxy tiers.
  Future<List<StreamCandidate>> _resolveSoundCloudViaProxy(Track track) async {
    final equivalents = await _searchYouTube(
      '${track.displayTitle} ${track.displayArtist}',
      maxInstances: 3,
    );
    if (equivalents.isEmpty) {
      throw const ExtractionException(
        'SoundCloud audio must be played through a proxy. '
        'No YouTube equivalent was found.',
      );
    }
    return _resolveProxiedStreams(equivalents.first);
  }

  /// Fires all Piped instances concurrently, each with a 5s timeout.
  Future<List<StreamCandidate>> _racePipedInstances(
    List<String> instances,
    Track track,
    Stopwatch stopwatch,
  ) async {
    final results = <StreamCandidate?>[];
    await Future.wait(instances.map((base) async {
      try {
        final url = await _resolvePiped(base, track, stopwatch)
            .timeout(const Duration(seconds: 5));
        results.add(_accept(url, 'piped:$base', 'piped_resolve', stopwatch));
      } catch (e) {
        results.add(null);
      }
    }));
    return results.whereType<StreamCandidate>().toList();
  }

  /// Fires all Invidious instances concurrently, each with a 5s timeout.
  Future<List<StreamCandidate>> _raceInvidiousInstances(
    List<String> instances,
    Track track,
    Stopwatch stopwatch,
  ) async {
    final results = <StreamCandidate?>[];
    await Future.wait(instances.map((base) async {
      final health = _instanceHealth[base] ?? InstanceHealth();
      _instanceHealth[base] = health;
      if (health.failureUntil != null &&
          DateTime.now().isBefore(health.failureUntil!)) {
        results.add(null);
        return;
      }
      try {
        final url = await _resolveFromInstance(base, track, stopwatch)
            .timeout(const Duration(seconds: 5));
        health.successes++;
        health.lastLatency = stopwatch.elapsed;
        health.failureUntil = null;
        _lastWorkingInstance = base;
        unawaited(_persistBestInstance());
        results.add(
          _accept(url, 'invidious:$base', 'inv_resolve', stopwatch),
        );
      } catch (e) {
        health.failures++;
        if (health.failures >= 2) {
          health.failureUntil = DateTime.now().add(const Duration(minutes: 10));
        }
        results.add(null);
      }
    }));
    return results.whereType<StreamCandidate>().toList();
  }

  Future<String> _resolveFromInstance(
    String base,
    Track track,
    Stopwatch stopwatch, {
    String? apiKey,
  }) async {
    final response = await _client
        .get(
          Uri.parse('$base/api/v1/videos/${track.id}?local=true'),
          headers: _serverHeaders('invidious', apiKey),
        )
        .timeout(const Duration(seconds: 6));
    if (response.statusCode != 200) {
      throw ExtractionException(
        'YouTube resolve failed (HTTP ${response.statusCode})',
      );
    }
    final data = parseInvidiousVideo(response.body);
    final formats = data['adaptive'] ?? <Map<String, dynamic>>[];
    final picked = pickIosAudioUrl(formats, quality: quality);
    final url = absoluteStreamUrl(base, picked);
    assertNotDirectYouTube(Uri.parse(url));
    _probeInBackground(url, 'youtube');
    return url;
  }

  /// Piped proxies streams through its own instance, hiding the user's IP.
  Future<String> _resolvePiped(
    String base,
    Track track,
    Stopwatch stopwatch, {
    String? apiKey,
  }) async {
    final response = await _client
        .get(
          Uri.parse('$base/api/v1/streams/${track.id}'),
          headers: _serverHeaders('piped', apiKey),
        )
        .timeout(const Duration(seconds: 6));
    if (response.statusCode != 200) {
      throw ExtractionException(
        'Piped resolve failed (HTTP ${response.statusCode})',
      );
    }
    final data = parseInvidiousVideo(response.body);
    final formats = data['adaptive'] ?? <Map<String, dynamic>>[];
    final picked = pickIosAudioUrl(formats, quality: quality);
    final url = absoluteStreamUrl(base, picked);
    assertNotDirectYouTube(Uri.parse(url));
    _probeInBackground(url, 'youtube');
    return url;
  }

  /// Testable public entry point for the cobalt tier.
  Future<String> resolveCobaltStream(
    String base,
    Track track, {
    String? apiKey,
  }) =>
      _resolveCobalt(base, track, _startTimer(), apiKey: apiKey);

  /// Testable public entry point for rotating cobalt seeds.
  Future<StreamCandidate> resolveCobaltRotating(Track track) =>
      _resolveCobaltRotating(track, _startTimer());

  /// cobalt's current API: POST directly on the server base URL with exactly
  /// the audio/proxy options below. Redirects are followed manually and only
  /// to cobalt hosts (package:http would otherwise follow them implicitly).
  Future<String> _resolveCobalt(
    String base,
    Track track,
    Stopwatch stopwatch, {
    String? apiKey,
  }) async {
    final target = Uri.parse(base);
    final response = await _sendNoRedirect(
      http.Request(
          'POST', target.replace(path: '/', query: null, fragment: null))
        ..headers.addAll(<String, String>{
          ..._youtubeHeaders(),
          // cobalt rejects the generic browser Accept value with
          // error.api.header.accept. It requires exactly application/json.
          'Accept': 'application/json',
          'Content-Type': 'application/json',
          if (apiKey != null && apiKey.isNotEmpty)
            'Authorization': 'Api-Key $apiKey',
        })
        ..body = jsonEncode(buildCobaltPayload(
          'https://www.youtube.com/watch?v=${track.id}',
        )),
      allowRedirect: (next) => _isCobaltRedirectTarget(target, next),
    );
    final body = await response.stream.bytesToString();
    if (_isAuthRequiredStatus(response.statusCode, body)) {
      throw _CobaltAuthException(
        'cobalt server requires authentication: $base',
      );
    }
    if (response.statusCode != 200) {
      throw ExtractionException(
        'cobalt resolve failed (HTTP ${response.statusCode})',
      );
    }
    final data = jsonDecode(body) as Map<String, dynamic>;
    final url = data['url']?.toString() ?? '';
    if (url.isEmpty) {
      throw const ExtractionException('cobalt returned no stream URL');
    }
    assertNotDirectYouTube(Uri.parse(url));
    _recordTiming('cobalt_resolve', stopwatch.elapsed, resolver: base);
    _probeInBackground(url, 'youtube');
    return url;
  }

  /// Rotates through the cobalt seeds. Auth-requiring servers are excluded
  /// for the lifetime of this service instance.
  Future<StreamCandidate> _resolveCobaltRotating(
    Track track,
    Stopwatch stopwatch,
  ) async {
    Object? lastError;
    for (var offset = 0; offset < _cobaltServers.length; offset++) {
      final index = (_cobaltCursor + offset) % _cobaltServers.length;
      final base = _cobaltServers[index];
      if (_cobaltAuthRequired.contains(base)) continue;
      _cobaltCursor = (index + 1) % _cobaltServers.length;
      try {
        final url = await _resolveCobalt(base, track, stopwatch);
        return _accept(url, 'cobalt:$base', 'cobalt_resolve', stopwatch);
      } on _CobaltAuthException catch (e) {
        _cobaltAuthRequired.add(base);
        lastError = e;
      } catch (e) {
        lastError = e;
      }
    }
    throw lastError is Exception
        ? lastError
        : const ExtractionException('All cobalt servers are unavailable.');
  }

  /// Resolves from a personal Invidious/Piped/cobalt server (tier 0).
  Future<String> _resolvePersonal(
    PersonalServer server,
    Track track,
    Stopwatch stopwatch,
  ) {
    switch (server.type) {
      case 'cobalt':
        return _resolveCobalt(
          server.url,
          track,
          stopwatch,
          apiKey: server.apiKey,
        );
      case 'piped':
        return _resolvePiped(
          server.url,
          track,
          stopwatch,
          apiKey: server.apiKey,
        );
      default:
        return _resolveFromInstance(
          server.url,
          track,
          stopwatch,
          apiKey: server.apiKey,
        );
    }
  }

  Future<VideoStream> resolveVideoStreamUrl(Track track) async {
    if (track.source != 'youtube') {
      throw const ExtractionException('Only YouTube results can be watched.');
    }
    return _withInstance((base) async {
      final response = await _client
          .get(
            Uri.parse('$base/api/v1/videos/${track.id}?local=true'),
            headers: _youtubeHeaders(),
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) {
        throw ExtractionException(
          'YouTube video resolve failed (HTTP ${response.statusCode})',
        );
      }
      final data = parseInvidiousVideo(response.body);
      final progressive = (data['progressive'] ?? <Map<String, dynamic>>[])
          .where((f) => (f['mime'] ?? '').toString().startsWith('video/mp4'))
          .where((f) => (f['url'] ?? '').toString().isNotEmpty)
          .toList();
      final failures = <Object>[];
      Future<VideoStream?> tryFormats(
        List<Map<String, dynamic>> formats, {
        required bool hasAudio,
      }) async {
        for (final format in formats) {
          final url = absoluteStreamUrl(base, format['url'] as String);
          try {
            await verifyStreamUrl(url, 'youtube');
            return VideoStream(url, hasAudio: hasAudio);
          } catch (error) {
            failures.add(error);
          }
        }
        return null;
      }

      progressive.sort((a, b) => quality == AudioQuality.dataSaver
          ? (a['bitrate'] as int).compareTo(b['bitrate'] as int)
          : (b['bitrate'] as int).compareTo(a['bitrate'] as int));
      final playableProgressive = await tryFormats(progressive, hasAudio: true);
      if (playableProgressive != null) return playableProgressive;

      final adaptive = (data['adaptive'] ?? <Map<String, dynamic>>[])
          .where((f) => (f['mime'] ?? '').toString().startsWith('video/mp4'))
          .where((f) => (f['url'] ?? '').toString().isNotEmpty)
          .toList();
      adaptive.sort((a, b) => quality == AudioQuality.dataSaver
          ? (a['bitrate'] as int).compareTo(b['bitrate'] as int)
          : (b['bitrate'] as int).compareTo(a['bitrate'] as int));
      final playableAdaptive = await tryFormats(adaptive, hasAudio: false);
      if (playableAdaptive != null) return playableAdaptive;

      if (failures.isEmpty) {
        throw ExtractionException('No MP4 stream for "${track.title}".');
      }
      throw ExtractionException(
        'No playable MP4 stream for "${track.title}" '
        '(${failures.length} format(s) failed).',
      );
    });
  }

  //--------------------------------------------------------------------------
  // SoundCloud
  //--------------------------------------------------------------------------

  Future<List<Track>> _searchSoundCloud(
    String query, {
    http.Client? client,
    SearchSession? session,
  }) async {
    final response = await _soundCloudGet(
      Uri.parse(
        'https://api-v2.soundcloud.com/search/tracks'
        '?q=${Uri.encodeComponent(query)}&limit=20',
      ),
      client: client,
      session: session,
    );
    if (response.statusCode != 200) {
      throw ExtractionException(
        'SoundCloud search failed (HTTP ${response.statusCode}).',
      );
    }
    final items = parseSoundCloudSearch(response.body);
    return items
        .map((item) {
          final id = item['id'] ?? '';
          if (id.isEmpty) return null;
          return Track(
            id: id,
            source: 'soundcloud',
            title: item['title'] ?? 'Untitled',
            artist: item['artist'] ?? 'Unknown artist',
            artworkUrl: item['artworkUrl'],
            duration: Duration(milliseconds: item['duration'] ?? 0),
          );
        })
        .whereType<Track>()
        .toList();
  }

  //--------------------------------------------------------------------------
  // Helpers
  //--------------------------------------------------------------------------

  List<Track> _dedupe(List<Track> tracks) {
    final seen = <String>{};
    return tracks
        .where((track) => seen.add('${track.source}|${track.id}'))
        .toList();
  }

  /// Turns relative Invidious URLs into absolute HTTPS URLs. ATS blocks any
  /// remaining http:// stream, so plain HTTP is upgraded rather than played.
  String absoluteStreamUrl(String base, String url) {
    final resolved = Uri.parse(base).resolve(url);
    final https = resolved.scheme == 'http'
        ? resolved.replace(scheme: 'https')
        : resolved;
    if (kDebugMode && https.toString() != url) {
      debugPrint('KERNL_STREAM resolved: ${_safeUrl(https.toString())}');
    }
    return https.toString();
  }

  /// Quick range GET before handing a URL to just_audio. This catches
  /// IP-locked googlevideo URLs, expired signatures and HTML error pages
  /// instead of letting AVPlayer sit in `loading` forever.
  ///
  /// The probe is bounded by [timeout] (3 seconds by default). Only the first
  /// chunk is read and the subscription is cancelled immediately, so a server
  /// that ignores Range can never stream the whole song into memory.
  Future<void> verifyStreamUrl(
    String url,
    String source, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final uri = Uri.parse(url);
    if (uri.scheme != 'https') {
      throw ExtractionException('Refusing non-HTTPS stream: ${_safeUrl(url)}');
    }
    assertNotDirectYouTube(uri);
    try {
      final request = http.Request('GET', uri)
        ..headers.addAll(<String, String>{
          ...streamHeaders(source),
          'Range': 'bytes=0-1023',
        });
      final response = await _client.send(request).timeout(timeout);
      final statusOk = response.statusCode == 200 || response.statusCode == 206;
      final type = (response.headers['content-type'] ?? '').toLowerCase();
      final typeOk = type.isEmpty ||
          type.startsWith('audio/') ||
          type.contains('mpegurl') ||
          type.contains('octet-stream') ||
          type.contains('mp4');

      final iterator = StreamIterator<List<int>>(response.stream);
      List<int>? firstChunk;
      try {
        final hasChunk = await iterator.moveNext().timeout(timeout);
        if (hasChunk) firstChunk = iterator.current;
      } on TimeoutException {
        throw ExtractionException(
          'Stream probe timed out waiting for body: ${_safeUrl(url)}',
        );
      } finally {
        await iterator.cancel().catchError((Object _) {});
      }

      if (!statusOk || !typeOk || firstChunk == null || firstChunk.isEmpty) {
        throw ExtractionException(
          'Stream probe failed (HTTP ${response.statusCode}, '
          'content-type: ${type.isEmpty ? 'none' : type}) for ${_safeUrl(url)}',
        );
      }
      if (kDebugMode) {
        debugPrint(
          'KERNL_STREAM probe OK ${response.statusCode} $type ${_safeUrl(url)}',
        );
      }
    } on ExtractionException {
      rethrow;
    } catch (e, st) {
      if (kDebugMode) debugPrint('KERNL_STREAM probe failed: $e\n$st');
      throw ExtractionException('Stream probe failed for ${_safeUrl(url)}: $e');
    }
  }

  String _safeUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    return uri.replace(queryParameters: const <String, String>{}).toString();
  }

  Map<String, String> _serverHeaders(String type, String? apiKey) =>
      <String, String>{
        ..._youtubeHeaders(),
        if (apiKey != null && apiKey.isNotEmpty)
          'Authorization': 'Api-Key $apiKey',
      };

  /// Sends [request] without package:http's implicit redirect following, so a
  /// cobalt response can never silently hand us a direct CDN URL.
  Future<http.StreamedResponse> _sendNoRedirect(
    http.Request request, {
    required bool Function(Uri next) allowRedirect,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    var current = request;
    final body = request.body;
    const redirects = <int>{301, 302, 303, 307, 308};
    for (var hop = 0; hop <= 3; hop++) {
      final response = await _client.send(current).timeout(timeout);
      final location = response.headers['location'];
      if (location == null || !redirects.contains(response.statusCode)) {
        return response;
      }
      await response.stream.drain<List<int>>(<int>[]);
      final next = current.url.resolve(location);
      if (next.scheme != 'https' && next.scheme != 'http') {
        throw ExtractionException(
          'Refusing cobalt redirect with scheme ${next.scheme}',
        );
      }
      if (!allowRedirect(next)) {
        throw ExtractionException(
          'Refusing redirect to non-cobalt host: ${next.host}',
        );
      }
      current = http.Request(current.method, next)
        ..headers.addAll(current.headers)
        ..body = body;
    }
    throw const ExtractionException('Too many redirects from cobalt server');
  }

  bool _isCobaltRedirectTarget(Uri base, Uri next) {
    if (next.scheme != 'https') return false;
    final host = next.host.toLowerCase();
    return host == base.host.toLowerCase() || host.contains('cobalt');
  }

  bool _isAuthRequiredStatus(int status, String body) {
    if (status == 401 || status == 402 || status == 403) return true;
    final lower = body.toLowerCase();
    return lower.contains('authorization required') ||
        lower.contains('api key required');
  }

  void _throwIfAuthRequired(int status, String body, String url) {
    if (_isAuthRequiredStatus(status, body)) {
      throw ExtractionException(
        '$url requires authentication or an API key (HTTP $status).',
      );
    }
  }

  Map<String, String> _youtubeHeaders() => const {
        'User-Agent': 'Mozilla/5.0 (iPhone; CPU iPhone OS 15_0 like Mac OS X) '
            'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.0 '
            'Mobile/15E148 Safari/604.1',
        'Accept': '*/*',
        'Accept-Language': 'en-US,en;q=0.9',
        'Referer': 'https://www.youtube.com/',
      };

  Map<String, String> _soundCloudHeaders() => const {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
            'AppleWebKit/537.36 (KHTML, like Gecko) '
            'Chrome/126.0.0.0 Safari/537.36',
        'Accept': 'application/json, text/plain, */*',
        'Accept-Language': 'en-US,en;q=0.9',
        'Referer': 'https://soundcloud.com/',
        'Origin': 'https://soundcloud.com',
      };

  Map<String, String> streamHeaders(String source) =>
      source == 'soundcloud' ? _soundCloudHeaders() : _youtubeHeaders();

  void dispose() {
    _busyRetryGeneration++;
    _busyRetryController.close();
    _client.close();
    _streamCache.clear();
    _candidateCache.clear();
    _inFlight.clear();
  }
}

class _CachedUrl {
  final String url;
  final DateTime expiresAt;
  const _CachedUrl(this.url, this.expiresAt);
}

class _CachedCandidates {
  final List<StreamCandidate> candidates;
  final DateTime expiresAt;
  const _CachedCandidates(this.candidates, this.expiresAt);
}

class AudioFormat {
  final int bitrate;
  final String url;
  final String mimeType;
  const AudioFormat({
    required this.bitrate,
    required this.url,
    required this.mimeType,
  });
}

class VideoFormat {
  final int bitrate;
  final String url;
  final String mimeType;
  const VideoFormat({
    required this.bitrate,
    required this.url,
    required this.mimeType,
  });
}

class VideoStream {
  final String url;
  final bool hasAudio;
  const VideoStream(this.url, {required this.hasAudio});
}

//----------------------------------------------------------------------------
// iOS-safe format selection
//----------------------------------------------------------------------------

const List<String> _unsupportedAudioTokens = <String>[
  'webm',
  'opus',
  'ogg',
  'vorbis',
  'flac',
];

bool _isUnsupportedAudioMime(String mime) {
  final value = mime.toLowerCase();
  return _unsupportedAudioTokens.any(value.contains);
}

bool _isAacMime(String mime) {
  final value = mime.toLowerCase();
  return (value.contains('audio/mp4') ||
          value.contains('audio/aac') ||
          value.contains('audio/m4a') ||
          value.contains('mp4a')) &&
      !_isUnsupportedAudioMime(value);
}

/// AVPlayer cannot decode WebM/Opus (itag 249/250/251). Select AAC in MP4,
/// preferring itag 140, and never fall back to an unsupported codec.
String pickIosAudioUrl(
  List<Map<String, dynamic>> formats, {
  AudioQuality quality = AudioQuality.auto,
}) {
  final usable = formats.where((f) {
    final mime = (f['mime'] ?? '').toString();
    final url = (f['url'] ?? '').toString();
    return url.isNotEmpty && _isAacMime(mime);
  }).toList();
  if (usable.isEmpty) {
    throw const ExtractionException(
      'No iOS-compatible AAC/MP4 audio stream. WebM/Opus was skipped.',
    );
  }
  usable.sort((a, b) {
    final aPreferred = _asInt(a['itag']) == 140 ? 1 : 0;
    final bPreferred = _asInt(b['itag']) == 140 ? 1 : 0;
    if (aPreferred != bPreferred) return bPreferred - aPreferred;
    final aBitrate = _asInt(a['bitrate']);
    final bBitrate = _asInt(b['bitrate']);
    return quality == AudioQuality.dataSaver
        ? aBitrate.compareTo(bBitrate)
        : bBitrate.compareTo(aBitrate);
  });
  return usable.first['url'] as String;
}

/// SoundCloud offers progressive MP3, HLS and Opus transcodings. Keep only
/// MP3/HLS/AAC so AVPlayer always receives a decodable stream.
Map<String, dynamic> pickSoundCloudUrl(
  List<Map<String, dynamic>> transcodings,
) {
  final usable = transcodings.where((item) {
    final mime = (item['mime'] ?? '').toString().toLowerCase();
    final url = (item['url'] ?? '').toString();
    if (url.isEmpty || _isUnsupportedAudioMime(mime)) return false;
    return mime.contains('audio/mpeg') ||
        mime.contains('audio/mp3') ||
        mime.contains('audio/mp4') ||
        mime.contains('mpegurl');
  }).toList();
  if (usable.isEmpty) {
    throw const ExtractionException(
      'No iOS-compatible SoundCloud stream. Opus was skipped.',
    );
  }
  final mp3 = usable.where((item) {
    final mime = (item['mime'] ?? '').toString().toLowerCase();
    return item['protocol'] == 'progressive' &&
        (mime.contains('audio/mpeg') || mime.contains('audio/mp3'));
  }).toList();
  if (mp3.isNotEmpty) return mp3.first;
  final hls = usable
      .where(
        (item) =>
            (item['mime'] ?? '').toString().toLowerCase().contains('mpegurl'),
      )
      .toList();
  if (hls.isNotEmpty) return hls.first;
  return usable.first;
}

//----------------------------------------------------------------------------
// Isolate-safe JSON parsers
//----------------------------------------------------------------------------

List<String> parseInstanceHealth(String body) {
  final decoded = jsonDecode(body) as List<dynamic>;
  final out = <String>[];
  for (final entry in decoded) {
    if (entry is! List || entry.length < 2 || entry[1] is! Map) continue;
    final info = entry[1] as Map;
    final uri = info['uri']?.toString() ?? '';
    final monitor = info['monitor'];
    final down = monitor is Map && monitor['down'] == true;
    if (info['api'] == true &&
        info['type']?.toString() == 'https' &&
        uri.isNotEmpty &&
        !down) {
      out.add(uri);
    }
  }
  return out;
}

List<Map<String, dynamic>> parseYouTubeSearch(String body) {
  final decoded = jsonDecode(body);
  final items = decoded is List<dynamic> ? decoded : const <dynamic>[];
  final out = <Map<String, dynamic>>[];
  for (final item in items) {
    if (item is! Map) continue;
    out.add({
      'videoId': (item['videoId'] ?? '').toString(),
      'title': (item['title'] ?? 'Untitled').toString(),
      'author': (item['authorName'] ?? 'Unknown artist').toString(),
      'authorId': (item['authorId'] ?? item['channelId'] ?? '').toString(),
      'lengthSeconds': _asInt(item['lengthSeconds']),
    });
  }
  return out;
}

List<Map<String, dynamic>> parseYouTubeRecommendations(String body) {
  final decoded = jsonDecode(body);
  if (decoded is! Map) return const <Map<String, dynamic>>[];
  final items = decoded['recommendedVideos'];
  if (items is! List) return const <Map<String, dynamic>>[];
  return items
      .whereType<Map>()
      .map((item) {
        return <String, dynamic>{
          'videoId': (item['videoId'] ?? '').toString(),
          'title': (item['title'] ?? 'Untitled').toString(),
          'author': (item['author'] ?? item['authorName'] ?? 'Unknown artist')
              .toString(),
          'authorId': (item['authorId'] ?? '').toString(),
          'lengthSeconds': _asInt(item['lengthSeconds']),
          'videoThumbnails': item['videoThumbnails'],
        };
      })
      .where((item) => (item['videoId'] as String).isNotEmpty)
      .toList();
}

List<YouTubePlaylistRecommendation> parseYouTubePlaylists(String body) {
  final decoded = jsonDecode(body);
  if (decoded is! List) {
    return const <YouTubePlaylistRecommendation>[];
  }
  return decoded
      .whereType<Map>()
      .map((item) {
        final id = (item['playlistId'] ?? '').toString();
        final thumbnail = (item['playlistThumbnail'] ??
                item['thumbnail'] ??
                item['thumbnailUrl'])
            ?.toString();
        return YouTubePlaylistRecommendation(
          id: id,
          title: (item['title'] ?? 'YouTube playlist').toString(),
          author: (item['author'] ?? item['authorName'] ?? 'YouTube user')
              .toString(),
          videoCount: _asInt(item['videoCount']),
          thumbnailUrl:
              thumbnail == null || thumbnail.isEmpty ? null : thumbnail,
        );
      })
      .where((playlist) => playlist.id.isNotEmpty)
      .toList();
}

Map<String, dynamic> parseInvidiousVideo(String body) {
  final json = jsonDecode(body) as Map<String, dynamic>;
  List<Map<String, dynamic>> formats(dynamic value) {
    final list = value is List<dynamic> ? value : const <dynamic>[];
    return list.whereType<Map>().map((f) {
      return <String, dynamic>{
        'mime': (f['mimeType'] ?? f['type'] ?? '').toString(),
        'url': (f['url'] ?? '').toString(),
        'bitrate': _asInt(f['bitrate']),
        'itag': _asInt(f['itag']),
      };
    }).toList();
  }

  return {
    'adaptive': formats(json['adaptiveFormats']),
    'progressive': formats(json['formatStreams']),
  };
}

List<Map<String, dynamic>> parseSoundCloudSearch(String body) {
  final decoded = jsonDecode(body);
  final items = decoded is Map
      ? (decoded['collection'] as List<dynamic>? ?? const <dynamic>[])
      : decoded is List<dynamic>
          ? decoded
          : const <dynamic>[];
  final out = <Map<String, dynamic>>[];
  for (final item in items) {
    if (item is! Map) continue;
    final user =
        item['user'] is Map ? item['user'] as Map : const <dynamic, dynamic>{};
    final artwork = item['artwork_url']?.toString() ?? '';
    out.add({
      'id': (item['id'] ?? '').toString(),
      'title': (item['title'] ?? 'Untitled').toString(),
      'artist': (user['username'] ?? 'Unknown artist').toString(),
      'artworkUrl':
          artwork.isEmpty ? null : artwork.replaceFirst('-large', '-t500x500'),
      'duration': _asInt(item['duration']),
    });
  }
  return out;
}

List<Map<String, dynamic>> parseSoundCloudTranscodings(String body) {
  final json = jsonDecode(body) as Map<String, dynamic>;
  final media = json['media'];
  final list = media is Map
      ? (media['transcodings'] as List<dynamic>? ?? const <dynamic>[])
      : const <dynamic>[];
  final out = <Map<String, dynamic>>[];
  for (final item in list) {
    if (item is! Map) continue;
    final format = item['format'];
    out.add({
      'protocol': format is Map ? (format['protocol'] ?? '').toString() : '',
      'mime': format is Map ? (format['mime_type'] ?? '').toString() : '',
      'url': (item['url'] ?? '').toString(),
    });
  }
  return out;
}

String parseSoundCloudMediaUrl(String body) {
  final json = jsonDecode(body) as Map<String, dynamic>;
  return (json['url'] ?? '').toString();
}

int _asInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? 0;
  return 0;
}

/// Tracks Invidious instance health (latency + failures) in memory.
class InstanceHealth {
  int failures = 0;
  int successes = 0;
  Duration? lastLatency;
  DateTime? failureUntil; // Skip this instance until this time.
}

/// A single timed stage in the playback start pipeline.
class _TimingEntry {
  final String stage;
  final Duration elapsed;
  final String? resolver;

  _TimingEntry(this.stage, this.elapsed, {this.resolver});
}
