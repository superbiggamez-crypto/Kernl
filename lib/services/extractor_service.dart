import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import '../models/track.dart';

enum AudioQuality { auto, high, dataSaver }

class ExtractionException implements Exception {
  final String message;
  const ExtractionException(this.message);

  @override
  String toString() => 'ExtractionException: $message';
}

/// Thrown when a superseded search is cancelled. Callers should ignore it.
class SearchCancelled implements Exception {
  const SearchCancelled();

  @override
  String toString() => 'SearchCancelled';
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

/// Live YouTube/SoundCloud metadata and stream resolution.
///
/// All HTTP traffic uses one reusable client. JSON parsing runs in an isolate
/// and resolved stream URLs are cached in memory (never on disk).
class ExtractorService {
  ExtractorService({http.Client? client, this.quality = AudioQuality.auto})
      : _client = client ?? http.Client();

  final http.Client _client;
  AudioQuality quality;

  /// Optional manual SoundCloud client ID. Blank means auto-detect.
  String soundCloudClientId = '';

  static const Duration _cacheTtl = Duration(hours: 1);
  static const Duration _streamTtl = Duration(minutes: 8);
  static const _soundCloudClientIdKey = 'kernl_soundcloud_client_id';
  static const _qualityKey = 'kernl_audio_quality';
  static const _directYouTubeFallbackKey = 'kernl_direct_youtube_fallback';
  static const _bestInstanceKey = 'kernl_best_instance';
  static const _personalServersKey = 'kernl_personal_servers';

  /// Personal YouTube/SoundCloud servers added by the user in Settings.
  /// Each entry: url, type ('invidious', 'piped', 'cobalt'), optional apiKey.
  final List<PersonalServer> _personalServers = <PersonalServer>[];

  static const List<String> _fallbackInstances = [
    'https://yt.chocolatemoo53.com',
    'https://inv.nadeko.net',
    'https://invidious.nerdvpn.de',
  ];

  static const List<String> _cobaltServers = [
    'https://cobaltapi.cjs.nz',
    'https://api.cobalt.liubquanti.click',
    'https://rue-cobalt.xenon.zone',
  ];

  List<String> _instances = List<String>.from(_fallbackInstances);
  DateTime? _instancesFetchedAt;
  String? _lastWorkingInstance;
  Future<void>? _instanceRefresh;

  String? _clientId;
  DateTime? _clientIdFetchedAt;

  /// Whether youtube_explode_dart may be used as a direct YouTube fallback.
  /// Default ON — user can disable in Settings to never expose their IP.
  bool directYouTubeFallback = true;

  final Map<String, _CachedUrl> _streamCache = <String, _CachedUrl>{};
  final Map<String, Future<String>> _inFlight = <String, Future<String>>{};

  /// Single reusable youtube_explode client for direct YouTube stream resolution.
  /// Only created lazily and only used after all Invidious candidates fail.
  YoutubeExplode? _yt;

  /// Tracks Invidious instance health (latency + failures) in memory.
  final Map<String, InstanceHealth> _instanceHealth = <String, InstanceHealth>{};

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
    directYouTubeFallback = prefs.getBool(_directYouTubeFallbackKey) ?? true;
    _lastWorkingInstance = prefs.getString(_bestInstanceKey);
    _loadPersonalServers(prefs);
  }

  Future<void> saveSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_soundCloudClientIdKey, soundCloudClientId.trim());
    await prefs.setString(_qualityKey, quality.name);
    await prefs.setBool(_directYouTubeFallbackKey, directYouTubeFallback);
    if (_lastWorkingInstance != null) {
      await prefs.setString(_bestInstanceKey, _lastWorkingInstance!);
    }
    await _savePersonalServers(prefs);
  }

  /// Persists personal servers to SharedPreferences.
  Future<void> _savePersonalServers(SharedPreferences prefs) async {
    final json = _personalServers.map((s) => {
      'url': s.url,
      'type': s.type,
      'apiKey': s.apiKey,
    }).toList();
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

  /// Loads personal servers from SharedPreferences.
  Future<void> _loadPersonalServers(SharedPreferences prefs) async {
    final json = prefs.getString(_personalServersKey);
    if (json == null) return;
    try {
      final List<dynamic> list = jsonDecode(json);
      _personalServers
        ..clear()
        ..addAll(list.map((e) => PersonalServer(
          url: e['url'] as String,
          type: e['type'] as String,
          apiKey: e['apiKey'] as String?,
        )));
    } catch (_) {
      // Ignore corrupt personal server data.
    }
  }

  /// Adds a personal server (Invidious/Piped/cobalt). Returns false if a
  /// server with the same URL already exists.
  Future<bool> addPersonalServer(PersonalServer server) async {
    if (_personalServers.any((s) => s.url == server.url)) return false;
    _personalServers.add(server);
    await _savePersonalServers(await SharedPreferences.getInstance());
    return true;
  }

  /// Removes a personal server by URL.
  Future<void> removePersonalServer(String url) async {
    _personalServers.removeWhere((s) => s.url == url);
    await _savePersonalServers(await SharedPreferences.getInstance());
  }

  /// Returns all personal servers.
  List<PersonalServer> get personalServers => List.unmodifiable(_personalServers);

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
      wave1, playlistId, page, stopwatch,
    );
    if (wave1Results.isNotEmpty) return wave1Results;

    // Wave 2: race next 2 instances if wave 1 had no successes.
    final wave2 = ordered.skip(2).take(2).toList();
    if (wave2.isNotEmpty) {
      final wave2Results = await _raceInvidiousPlaylistItems(
        wave2, playlistId, page, stopwatch,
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
          health.failureUntil =
              DateTime.now().add(const Duration(minutes: 10));
        }
        results.add(null);
      }
    }));
    return results.whereType<List<Map<String, dynamic>>>().first;
  }

  Future<String> _clientIdNow({http.Client? client, SearchSession? session}) async {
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
    final resolveData = jsonDecode(resolveResponse.body) as Map<String, dynamic>;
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
    if (source == 'youtube' || source == 'all') {
      futures.add(_searchYouTube(term, client: client, session: session));
    }
    if (source == 'soundcloud' || source == 'all') {
      futures.add(_searchSoundCloud(term, client: client, session: session));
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
  Future<String> resolveStreamUrl(Track track, {bool forceRefresh = false}) {
    final key = '${track.source}|${track.id}';
    if (!forceRefresh) {
      final cached = _streamCache[key];
      if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
        return Future<String>.value(cached.url);
      }
      final pending = _inFlight[key];
      if (pending != null) return pending;
    } else {
      _streamCache.remove(key);
    }

    final future = (track.source == 'soundcloud'
            ? _resolveSoundCloudStream(track).then((url) =>
                <StreamCandidate>[StreamCandidate(url, 'soundcloud')])
            : _resolveYouTubeStream(track))
        .timeout(const Duration(seconds: 12))
        .then((candidates) {
      if (candidates.isEmpty) {
        throw const ExtractionException('No stream candidates available.');
      }
      final url = candidates.first.url;
      _streamCache[key] = _CachedUrl(
        url,
        DateTime.now().add(_streamTtl),
      );
      return url;
    }).whenComplete(() => _inFlight.remove(key));

    _inFlight[key] = future;
    return future;
  }

  /// Returns all stream candidates in priority order. The player tries them
  /// sequentially with a 6s ready timeout per candidate. SoundCloud returns a
  /// single candidate; YouTube returns Invidious candidates first, then the
  /// direct youtube_explode backup (only if [directYouTubeFallback] is ON).
  Future<List<StreamCandidate>> resolveStreamUrlCandidates(
    Track track, {
    bool forceRefresh = false,
  }) async {
    final key = '${track.source}|${track.id}';
    if (!forceRefresh) {
      final cached = _streamCache[key];
      if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
        return <StreamCandidate>[
          StreamCandidate(cached.url, track.source == 'soundcloud'
              ? 'soundcloud'
              : 'invidious:cached'),
        ];
      }
      final pending = _inFlight[key];
      if (pending != null) {
        final result = await pending;
        return <StreamCandidate>[StreamCandidate(result, track.source)];
      }
    } else {
      _streamCache.remove(key);
    }

    final candidates = track.source == 'soundcloud'
        ? <StreamCandidate>[
            StreamCandidate(
                await _resolveSoundCloudStream(track), 'soundcloud')]
        : await _resolveYouTubeStream(track);

    if (candidates.isNotEmpty) {
      _streamCache[key] = _CachedUrl(
        candidates.first.url,
        DateTime.now().add(_streamTtl),
      );
    }
    return candidates;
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

  void invalidateStreamUrl(Track track) =>
      _streamCache.remove('${track.source}|${track.id}');

  Future<List<Track>> getRelated(Track track, {int limit = 10}) async {
    final results = await search('${track.title} ${track.artist}',
        source: track.source == 'soundcloud' ? 'soundcloud' : 'youtube');
    return results.where((t) => t.id != track.id).take(limit).toList();
  }

  Future<List<Track>> getRelatedItems(Track track, {int limit = 10}) =>
      getRelated(track, limit: limit);

  Future<List<Track>> getSameArtist(Track track, {int limit = 10}) async {
    final results = await search(track.artist, source: track.source);
    return results.where((t) => t.id != track.id).take(limit).toList();
  }

  bool isSongTrack(Track track) {
    if (track.source == 'soundcloud') return true;
    final title = track.title.toLowerCase();
    final artist = track.artist.toLowerCase();
    const notSongs = [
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
    ];
    if (notSongs.any(title.contains)) return false;
    const hints = [
      'official audio',
      'official video',
      'official music video',
      'audio',
      'lyrics',
      'lyric',
      'vevo',
      'music',
      'visualizer',
      'full song',
      'single',
    ];
    if (hints.any((k) => title.contains(k) || artist.contains(k))) return true;
    return track.duration >= const Duration(seconds: 45) &&
        track.duration <= const Duration(minutes: 15);
  }

  //--------------------------------------------------------------------------
  // YouTube
  //--------------------------------------------------------------------------

  Future<List<Track>> _searchYouTube(
    String query, {
    http.Client? client,
    SearchSession? session,
  }) async {
    final active = client ?? _client;
    return _withInstance((base) async {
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
      return items
          .map((item) {
            final id = item['videoId'] ?? '';
            if (id.isEmpty) return null;
            return Track(
              id: id,
              source: 'youtube',
              title: item['title'] ?? 'Untitled',
              artist: item['author'] ?? 'Unknown artist',
              artworkUrl: 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
              duration: Duration(seconds: item['lengthSeconds'] ?? 0),
            );
          })
          .whereType<Track>()
          .toList();
    }, session: session, maxInstances: 2);
  }

  /// Returns stream candidates in priority order:
  ///   Tier 0: Personal servers (tried first, raced together)
  ///   Tier 1: Invidious wave 1 — race 2 healthiest instances in parallel
  ///   Tier 2: Piped wave 1 — race 2 healthiest instances in parallel
  ///   Tier 3: cobalt (tunnel mode only)
  ///   Tier 4 (fallback): youtube_explode_dart — only if
  ///   [directYouTubeFallback] is ON
  ///
  /// Candidates are returned fastest-first within each tier. The player tries
  /// them sequentially with a 6s ready timeout per candidate.
  Future<List<StreamCandidate>> _resolveYouTubeStream(Track track) async {
    final stopwatch = _startTimer();
    final candidates = <StreamCandidate>[];

    // --- Tier 0: Personal servers (tried first, raced together) ---
    if (_personalServers.isNotEmpty) {
      final personalResults = await Future.wait(_personalServers.map((s) async {
        try {
          final url = await _resolvePersonalInstance(
            s.url, track, stopwatch, s.apiKey ?? '',
          ).timeout(const Duration(seconds: 5));
          return StreamCandidate(url, 'personal:${s.url}');
        } catch (e) {
          return null;
        }
      }));
      candidates.addAll(personalResults.whereType<StreamCandidate>());
      if (candidates.isNotEmpty) return candidates;
    }

    // Build ordered instance list: best instance first, then healthy others.
    final ordered = <String>[
      if (_lastWorkingInstance != null) _lastWorkingInstance!,
      ...(await _instancesNow()).where((base) => base != _lastWorkingInstance),
    ].take(4).toList();

    if (ordered.isNotEmpty) {
      // --- Tier 1: race 2 healthiest Invidious instances in parallel ---
      final wave1 = ordered.take(2).toList();
      final wave1Results = await _raceInvidiousInstances(
        wave1, track, stopwatch,
      );
      candidates.addAll(wave1Results);

      // --- Tier 2: race 2 Piped instances in parallel ---
      if (candidates.isEmpty) {
        final wave2 = ordered.skip(2).take(2).toList();
        if (wave2.isNotEmpty) {
          final wave2Results = await _racePipedInstances(
            wave2, track, stopwatch,
          );
          candidates.addAll(wave2Results);
        }
      }
    }

    // --- Tier 3: cobalt (tunnel mode only) ---
    if (candidates.isEmpty) {
      try {
        final cobaltUrl = _cobaltServers.isNotEmpty
            ? _cobaltServers.first
            : 'https://cobaltapi.cjs.nz';
        final url = await _resolveCobalt(cobaltUrl, track, stopwatch);
        candidates.add(StreamCandidate(url, 'cobalt:$cobaltUrl'));
      } catch (e, st) {
        _recordTiming('cobalt_fail', stopwatch.elapsed,
            resolver: 'cobalt');
        if (kDebugMode) {
          debugPrint('KERNL_COBALT_FAILED: $e\n$st');
        }
      }
    }

    // --- Tier 4 (fallback): youtube_explode_dart (never hedged) ---
    if (candidates.isEmpty && directYouTubeFallback) {
      try {
        final url = await _resolveYouTubeExplode(
          track,
          ytClients: const [
            YoutubeApiClient.androidVr,
            YoutubeApiClient.safari,
          ],
        ).timeout(const Duration(seconds: 4));
        _recordTiming('ytexplode_resolve', stopwatch.elapsed,
            resolver: 'youtube_explode/androidVr,safari');
        candidates.add(StreamCandidate(
          url,
          'youtube_explode/androidVr,safari',
        ));
      } catch (e, st) {
        _recordTiming('ytexplode_fail', stopwatch.elapsed,
            resolver: 'youtube_explode');
        if (kDebugMode) {
          debugPrint('KERNL_YT_EXPLODE_FAILED: $e\n$st');
        }
        rethrow;
      }
    }

    if (candidates.isEmpty) {
      throw const ExtractionException(
        'No working YouTube resolver available. '
        'Invidious instances failed and direct fallback is disabled.',
      );
    }

    return candidates;
  }

  /// Fires all Piped instances concurrently, each with a 5s timeout.
  /// Returns successes in input order (which is health-sorted).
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
        results.add(StreamCandidate(url, 'piped:$base'));
      } catch (e) {
        results.add(null);
      }
    }));
    return results.whereType<StreamCandidate>().toList();
  }

  /// Fires all Invidious instances concurrently, each with a 5s timeout.
  /// Returns successes in input order (which is health-sorted).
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
        results.add(StreamCandidate(url, 'invidious:$base'));
      } catch (e) {
        health.failures++;
        if (health.failures >= 2) {
          health.failureUntil =
              DateTime.now().add(const Duration(minutes: 10));
        }
        results.add(null);
      }
    }));
    return results.whereType<StreamCandidate>().toList();
  }

  /// Resolves a YouTube stream URL using youtube_explode_dart directly.
  /// Picks AAC/MP4 (prefer itag 140), never WebM/Opus.
  Future<String> _resolveYouTubeExplode(
    Track track, {
    List<YoutubeApiClient>? ytClients,
  }) async {
    _yt ??= YoutubeExplode();
    final manifest = await _yt!.videos.streams.getManifest(
      track.id,
      ytClients: ytClients,
    );
    final audioOnly = manifest.audioOnly;

    // Prefer itag 140 (AAC in MP4), then any AAC/MP4 stream.
    AudioOnlyStreamInfo? picked;
    for (final stream in audioOnly) {
      final is140 = stream.tag == 140;
      final isAacMp4 = stream.container == StreamContainer.mp4 &&
          (stream.audioCodec.contains('mp4a') ||
              stream.audioCodec.contains('aac') ||
              stream.codec.parameters['codecs']?.contains('mp4a') == true);
      if (is140 || isAacMp4) {
        picked = stream;
        if (is140) break;
      }
    }
    if (picked == null) {
      throw const ExtractionException(
        'youtube_explode: no AAC/MP4 audio stream available.',
      );
    }

    return picked.url.toString();
  }

  Future<String> _resolveFromInstance(String base, Track track,
      Stopwatch stopwatch) async {
    final response = await _client
        .get(
          Uri.parse('$base/api/v1/videos/${track.id}?local=true'),
          headers: _youtubeHeaders(),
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
    // Probe in the background — do not block playback start on it.
    unawaited(verifyStreamUrl(url, 'youtube'));
    _recordTiming('inv_resolve', stopwatch.elapsed, resolver: base);
    return url;
  }

  /// Resolves a YouTube stream URL using the Piped API (iOS 15+).
  /// Piped proxies streams through its own server, hiding the user's IP.
  /// Returns the direct stream URL.
  Future<String> _resolvePiped(String base, Track track,
      Stopwatch stopwatch) async {
    // Piped instance API: /api/v1/streams/{videoId}
    final response = await _client
        .get(
          Uri.parse('$base/api/v1/streams/${track.id}'),
          headers: _youtubeHeaders(),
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
    // Probe in the background — do not block playback start on it.
    unawaited(verifyStreamUrl(url, 'youtube'));
    _recordTiming('piped_resolve', stopwatch.elapsed, resolver: base);
    return url;
  }

  /// Resolves a YouTube stream URL using a cobalt instance (tunnel mode only).
  /// cobalt proxies streams and never exposes the user's IP.
  /// `ytClients` must contain clients that don't require the Deno JS solver
  /// (e.g. androidVr, safari).
  Future<String> _resolveCobalt(String base, Track track,
      Stopwatch stopwatch) async {
    final response = await _client
        .post(
          Uri.parse('$base/api/v1/stream'),
          headers: <String, String>{
            ..._youtubeHeaders(),
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'url': 'https://www.youtube.com/watch?v=${track.id}',
            'quality': 'audio',
            'format': 'mp3',
          }),
        )
        .timeout(const Duration(seconds: 6));
    if (response.statusCode != 200) {
      throw ExtractionException(
        'cobalt resolve failed (HTTP ${response.statusCode})',
      );
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    final url = data['url'] as String?;
    if (url == null || url.isEmpty) {
      throw const ExtractionException(
        'cobalt returned no stream URL',
      );
    }
    // cobalt may return a direct URL; probe in background to validate.
    unawaited(verifyStreamUrl(url, 'youtube'));
    _recordTiming('cobalt_resolve', stopwatch.elapsed, resolver: base);
    return url;
  }

  /// Resolves a YouTube stream URL from a personal (user-added) Invidious
  /// instance. Personal servers are tried FIRST (tier 0), before any public
  /// instance, and are never removed by discovery or cooldowns.
  Future<String> _resolvePersonalInstance(String base, Track track,
      Stopwatch stopwatch, String clientId) async {
    final headers = <String, String>{
      ..._youtubeHeaders(),
      if (clientId.isNotEmpty) 'Authorization': 'Api-Key $clientId',
    };
    final response = await _client
        .get(
          Uri.parse('$base/api/v1/videos/${track.id}?local=true'),
          headers: headers,
        )
        .timeout(const Duration(seconds: 6));
    if (response.statusCode != 200) {
      throw ExtractionException(
        'Personal instance resolve failed (HTTP ${response.statusCode})',
      );
    }
    final data = parseInvidiousVideo(response.body);
    final formats = data['adaptive'] ?? <Map<String, dynamic>>[];
    final picked = pickIosAudioUrl(formats, quality: quality);
    final url = absoluteStreamUrl(base, picked);
    // Probe in the background — do not block playback start on it.
    unawaited(verifyStreamUrl(url, 'youtube'));
    _recordTiming('personal_resolve', stopwatch.elapsed, resolver: base);
    return url;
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
      if (progressive.isNotEmpty) {
        progressive.sort((a, b) => quality == AudioQuality.dataSaver
            ? (a['bitrate'] as int).compareTo(b['bitrate'] as int)
            : (b['bitrate'] as int).compareTo(a['bitrate'] as int));
        final url = absoluteStreamUrl(base, progressive.first['url'] as String);
        await verifyStreamUrl(url, 'youtube');
        return VideoStream(url, hasAudio: true);
      }
      final adaptive = (data['adaptive'] ?? <Map<String, dynamic>>[])
          .where((f) => (f['mime'] ?? '').toString().startsWith('video/mp4'))
          .where((f) => (f['url'] ?? '').toString().isNotEmpty)
          .toList();
      if (adaptive.isEmpty) {
        throw ExtractionException('No MP4 stream for "${track.title}".');
      }
      adaptive.sort((a, b) => quality == AudioQuality.dataSaver
          ? (a['bitrate'] as int).compareTo(b['bitrate'] as int)
          : (b['bitrate'] as int).compareTo(a['bitrate'] as int));
      final url = absoluteStreamUrl(base, adaptive.first['url'] as String);
      await verifyStreamUrl(url, 'youtube');
      return VideoStream(url, hasAudio: false);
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

  Future<String> _resolveSoundCloudStream(Track track) async {
    final trackResponse = await _soundCloudGet(
      Uri.parse('https://api-v2.soundcloud.com/tracks/${track.id}'),
    );
    if (trackResponse.statusCode != 200) {
      throw ExtractionException(
        'SoundCloud resolve failed (HTTP ${trackResponse.statusCode}).',
      );
    }
    final transcodings = parseSoundCloudTranscodings(trackResponse.body);
    if (transcodings.isEmpty) {
      throw ExtractionException('No streamable audio for "${track.title}".');
    }
    final chosen = pickSoundCloudUrl(transcodings);
    final mediaUrl = chosen['url'] ?? '';
    if (mediaUrl.isEmpty) {
      throw const ExtractionException('SoundCloud returned no media URL.');
    }
    final mediaResponse = await _soundCloudGet(Uri.parse(mediaUrl));
    if (mediaResponse.statusCode != 200) {
      throw ExtractionException(
        'SoundCloud media failed (HTTP ${mediaResponse.statusCode}).',
      );
    }
    final url = parseSoundCloudMediaUrl(mediaResponse.body);
    if (url.isEmpty) {
      throw const ExtractionException('SoundCloud returned no CDN stream.');
    }
    final resolved = absoluteStreamUrl('https://soundcloud.com', url);
    await verifyStreamUrl(resolved, 'soundcloud');
    return resolved;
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
  /// The whole probe is bounded to 5 seconds. We read only the first chunk
  /// (canceling the subscription immediately) so a server that ignores Range
  /// can never stream the whole song into memory.
  Future<void> verifyStreamUrl(String url, String source) async {
    final uri = Uri.parse(url);
    if (uri.scheme != 'https') {
      throw ExtractionException('Refusing non-HTTPS stream: ${_safeUrl(url)}');
    }
    try {
      final request = http.Request('GET', uri)
        ..headers.addAll(<String, String>{
          ...streamHeaders(source),
          'Range': 'bytes=0-1023',
        });
      final response =
          await _client.send(request).timeout(const Duration(seconds: 3));
      final statusOk = response.statusCode == 200 || response.statusCode == 206;
      final type = (response.headers['content-type'] ?? '').toLowerCase();
      final typeOk = type.isEmpty ||
          type.startsWith('audio/') ||
          type.contains('mpegurl') ||
          type.contains('octet-stream') ||
          type.contains('mp4');

      final bytes = <int>[];
      try {
        final first = await response.stream.first.timeout(const Duration(seconds: 2));
        bytes.addAll(first);
      } on TimeoutException {
        throw ExtractionException(
          'Stream probe timed out waiting for body: ${_safeUrl(url)}',
        );
      }

      if (!statusOk || !typeOk || bytes.isEmpty) {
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
    _yt?.close();
    _client.close();
    _streamCache.clear();
    _inFlight.clear();
  }
}

class _CachedUrl {
  final String url;
  final DateTime expiresAt;
  const _CachedUrl(this.url, this.expiresAt);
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
      'lengthSeconds': _asInt(item['lengthSeconds']),
    });
  }
  return out;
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

