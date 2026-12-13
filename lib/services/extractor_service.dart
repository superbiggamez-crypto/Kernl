import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/track.dart';
import 'dj/dj_controller.dart';
import 'history_manager.dart';
import 'instance_manager.dart';
import 'temp_file_manager.dart';

/// Audio quality preference for stream selection.
enum AudioQuality {
  auto,
  high,
  medium,
  low,
  dataSaver,
}

/// Internal store for server secrets (API keys, etc.).
abstract class ServerSecretStore {
  const ServerSecretStore();

  Future<String?> get(String key);
  Future<void> set(String key, String value);
  Future<void> delete(String key);
}

/// Keychain-backed secret store for iOS/macOS.
class _KeychainServerSecretStore extends ServerSecretStore {
  const _KeychainServerSecretStore();

  @override
  Future<String?> get(String key) async => null;

  @override
  Future<void> set(String key, String value) async {}

  @override
  Future<void> delete(String key) async {}
}

/// Busy retry status for UI banner.
class BusyRetryStatus {
  const BusyRetryStatus({
    required this.attempt,
    required this.nextRetryIn,
    required this.done,
    this.message,
  });

  final int attempt; // 0 = first wait, 1 = first retry, 2 = second retry
  final Duration nextRetryIn;
  final bool done;
  final String? message;

  static const String busyMessage = 'All servers are busy. Retrying…';

  BusyRetryStatus copyWith({
    int? attempt,
    Duration? nextRetryIn,
    bool? done,
    String? message,
  }) {
    return BusyRetryStatus(
      attempt: attempt ?? this.attempt,
      nextRetryIn: nextRetryIn ?? this.nextRetryIn,
      done: done ?? this.done,
      message: message ?? this.message,
    );
  }
}

/// Cache entry for search results.
class _CachedSearch {
  final List<Track> results;
  final DateTime expiresAt;

  _CachedSearch(this.results, this.expiresAt);

  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

/// Cache entry for stream URLs.
class _CachedStream {
  final String url;
  final DateTime expiresAt;

  _CachedStream(this.url, this.expiresAt);

  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

/// Quality-aware cache key generator.
String _streamCacheKey(String source, String id, AudioQuality quality) =>
    'stream|$source|$id|${quality.index}';

/// Pre-computed format metadata for efficient sorting.
class _FormatCandidate {
  final Map<String, dynamic> format;
  final int itag;
  final int bitrate;
  final int rank;

  _FormatCandidate(this.format, this.itag, this.bitrate, this.rank);
}

/// Cached player JS data for n-parameter transformation.
class _PlayerJsCache {
  final String jsUrl;
  final String transformFunctionBody;
  final DateTime expiresAt;

  _PlayerJsCache(this.jsUrl, this.transformFunctionBody, this.expiresAt);

  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

/// Configuration constants.
const Duration kBusyRetryFirstDelay = Duration(seconds: 5);
const Duration kBusyRetrySecondDelay = Duration(seconds: 15);
const Duration kCandidateResolveBudget = Duration(seconds: 8);
const int kDislikeThresholdPercent = 30;
const int kListenThresholdPercent = 70;
const String kHistoryKey = 'kernl_play_history';
const String kRecentSearchesKey = 'kernl_recent_searches';

/// YouTube Music InnerTube client configuration.
const String _ytMusicApiKey = 'AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8';
const String _ytMusicClientName = 'WEB_REMIX';
const String _ytMusicClientVersion = '1.20251020.01.00';
const String _ytMusicBaseUrl = 'https://music.youtube.com/youtubei/v1';

/// Personal server types supported.
const Set<String> personalServerTypes = <String>{
  'invidious',
  'piped',
  'cobalt',
};

/// Generate a stable ID from a URL.
String _generateServerId(String url) {
  return url.hashCode.toString();
}

/// Generate a display name from a URL.
String _generateServerName(String url) {
  try {
    final uri = Uri.parse(url);
    return uri.host;
  } catch (_) {
    return url;
  }
}

/// A user-configured personal proxy server.
class PersonalServer {
  final String id;
  final String name;
  final String type; // 'invidious' | 'piped' | 'cobalt'
  final String url;
  final String? apiKey;

  PersonalServer({
    String? id,
    String? name,
    required this.type,
    required this.url,
    this.apiKey,
  })  : id = id ?? _generateServerId(url),
        name = name ?? _generateServerName(url);

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'type': type,
        'url': url,
        if (apiKey != null) 'apiKey': apiKey,
      };

  factory PersonalServer.fromJson(Map<String, dynamic> json) => PersonalServer(
        id: json['id'] as String,
        name: json['name'] as String,
        type: json['type'] as String,
        url: json['url'] as String,
        apiKey: json['apiKey'] as String?,
      );
}

/// Main extraction service for YouTube Music (InnerTube WEB_REMIX) + SoundCloud
/// with Invidious/Piped/cobalt fallbacks.
class ExtractorService {
  ExtractorService({
    http.Client? client,
    this.quality = AudioQuality.auto,
    ServerSecretStore? secretStore,
    Duration firstBusyRetryDelay = kBusyRetryFirstDelay,
    Duration secondBusyRetryDelay = kBusyRetrySecondDelay,
    Duration candidateResolveBudget = kCandidateResolveBudget,
  })  : _client = client ?? http.Client(),
        _secrets = secretStore ?? const _KeychainServerSecretStore(),
        _firstBusyRetryDelay = firstBusyRetryDelay,
        _secondBusyRetryDelay = secondBusyRetryDelay,
        _candidateResolveBudget = candidateResolveBudget,
        _busyRetryController = StreamController<BusyRetryStatus>.broadcast() {
    _busyRetryController.add(const BusyRetryStatus(
      attempt: 0,
      nextRetryIn: Duration.zero,
      done: true,
    ));
    _loadSettings();
  }

  final http.Client _client;
  final ServerSecretStore _secrets;

  /// Current audio quality preference.
  AudioQuality quality;

  /// Injectable schedule for the busy-server retry flow (defaults 5s/15s).
  final Duration _firstBusyRetryDelay;
  final Duration _secondBusyRetryDelay;

  /// Injectable ceiling for collecting all proxy-tier candidates.
  final Duration _candidateResolveBudget;

  /// Optional manual SoundCloud client ID, used for search/metadata only.
  String soundCloudClientId = '';

  // --- Constants ------------------------------------------------------------

  static const Duration _cacheTtl = Duration(hours: 1);
  static const Duration _streamTtl = Duration(minutes: 30);
  static const Duration _personalServerCooldown = Duration(minutes: 2);

  static const Duration _streamProbeTimeout = Duration(seconds: 2);
  static const Duration _candidateRankBudget = Duration(milliseconds: 1200);

  static const String _soundCloudClientIdKey = 'kernl_soundcloud_client_id';
  static const String _qualityKey = 'kernl_audio_quality';
  static const String _bestInstanceKey = 'kernl_best_instance';
  static const String _personalServersKey = 'kernl_personal_servers';
  static const String _personalApiKeyPrefix = 'kernl.personal.server.api_key.';

  // --- Instance state -------------------------------------------------------

  /// Personal servers added by the user in Settings. Tried first (tier 0) and
  /// never removed by discovery — failures only apply a short cooldown.
  final List<PersonalServer> _personalServers = <PersonalServer>[];
  final Map<String, DateTime> _personalCooldowns = <String, DateTime>{};

  // Cache for search results
  final Map<String, _CachedSearch> _searchCache = <String, _CachedSearch>{};
  final Map<String, _CachedStream> _streamCache = <String, _CachedStream>{};

  // Disk cache for stream URLs (persists across app restarts)
  String? _streamCacheDir;

  // Player JS cache for n-parameter signature transformation
  _PlayerJsCache? _playerJsCache;
  static const Duration _playerJsCacheTtl = Duration(hours: 6);

  // Busy retry status
  final StreamController<BusyRetryStatus> _busyRetryController;
  String? _lastWorkingInstance;
  bool _settingsLoaded = false;

  // --- Public getters -------------------------------------------------------

  /// YouTube Music InnerTube API key.
  String get ytMusicApiKey => _ytMusicApiKey;

  /// Stream of busy retry status for UI banner.
  Stream<BusyRetryStatus> get busyRetryStatus => _busyRetryController.stream;

  /// Last busy retry status for initial UI render.
  BusyRetryStatus get lastBusyRetryStatus {
    return const BusyRetryStatus(
      attempt: 0,
      nextRetryIn: Duration.zero,
      done: true,
    );
  }

  /// Last working proxy instance name (for display in import UI).
  String? get lastWorkingInstance => _lastWorkingInstance;

  /// List of personal servers.
  List<PersonalServer> get personalServers => List.unmodifiable(_personalServers);

  /// Cached random IP for session (avoids re-generation on every request).
  String? _cachedRandomIp;

  /// Generate a randomized X-Forwarded-For header value to avoid IP-based rate limiting.
  String randomIp() {
    if (_cachedRandomIp != null) return _cachedRandomIp!;
    final random = Random.secure();
    final octets = List.generate(4, (_) => random.nextInt(256));
    _cachedRandomIp = octets.join('.');
    return _cachedRandomIp!;
  }

  // --- Settings Persistence -------------------------------------------------

  /// Load settings from SharedPreferences.
  Future<void> loadSettings() async {
    await _loadSettings();
  }

  Future<void> _loadSettings() async {
    if (_settingsLoaded) return;
    final prefs = await SharedPreferences.getInstance();

    // Load audio quality
    final qualityIndex = prefs.getInt(_qualityKey) ?? 0;
    if (qualityIndex >= 0 && qualityIndex < AudioQuality.values.length) {
      quality = AudioQuality.values[qualityIndex];
    }

    // Load SoundCloud client ID
    soundCloudClientId = prefs.getString(_soundCloudClientIdKey) ?? '';

    // Load personal servers
    final serverStrings = prefs.getStringList(_personalServersKey) ?? const <String>[];
    _personalServers.clear();
    for (final s in serverStrings) {
      try {
        final json = jsonDecode(s) as Map<String, dynamic>;
        _personalServers.add(PersonalServer.fromJson(json));
      } catch (_) {
        // Skip corrupt entries
      }
    }

    _settingsLoaded = true;
  }

  Future<void> saveSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_qualityKey, quality.index);
    await prefs.setString(_soundCloudClientIdKey, soundCloudClientId);
    await prefs.setStringList(
      _personalServersKey,
      _personalServers.map((s) => jsonEncode(s.toJson())).toList(),
    );
  }

  /// Update audio quality and persist.
  void setQuality(AudioQuality newQuality) {
    quality = newQuality;
    unawaited(saveSettings());
  }

  /// Invalidate cached SoundCloud client ID to force re-detection.
  void invalidateClientId() {
    soundCloudClientId = '';
    unawaited(saveSettings());
  }

  /// Sanitize a cache key for use as a filename.
  String _safeKey(String key) =>
      key.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');

  /// Initialize disk cache directory for stream URLs.
  /// Safe to call after first frame.
  Future<void> initStreamCache() async {
    try {
      _streamCacheDir = (await getTemporaryDirectory()).path;
    } catch (_) {
      // Disk cache unavailable.
    }
  }

  /// Read a cached stream URL from disk.
  Future<String?> _readStreamDiskCache(String cacheKey) async {
    if (_streamCacheDir == null) return null;
    final file = File('$_streamCacheDir/stream_${_safeKey(cacheKey)}.json');
    if (!await file.exists()) return null;
    try {
      final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final expires = DateTime.parse(json['expiresAt'] as String);
      if (!expires.isAfter(DateTime.now())) return null;
      return json['url'] as String;
    } catch (_) {
      return null;
    }
  }

  /// Write a stream URL to disk cache.
  Future<void> _writeStreamDiskCache(String cacheKey, String url) async {
    if (_streamCacheDir == null) return;
    try {
      final file = File('$_streamCacheDir/stream_${_safeKey(cacheKey)}.json');
      await file.writeAsString(jsonEncode(<String, dynamic>{
        'url': url,
        'expiresAt': DateTime.now().add(_streamTtl).toIso8601String(),
      }));
    } catch (_) {
      // Disk cache write failure is non-fatal.
    }
  }

  /// Check if a personal server is currently cooling down.
  bool isPersonalServerCoolingDown(String url) {
    final server = _personalServers.firstWhere(
      (s) => s.url == url,
      orElse: () => PersonalServer(type: '', url: ''),
    );
    if (server.id.isEmpty) return false;
    final cooldown = _personalCooldowns[server.id];
    if (cooldown == null) return false;
    return DateTime.now().isBefore(cooldown);
  }

  /// Add a personal server after validating it works.
  ///
  /// Returns true if added, false if already exists.
  Future<bool> addPersonalServer(PersonalServer server) async {
    // Check for duplicate URL
    if (_personalServers.any((s) => s.url == server.url)) {
      return false;
    }

    // Validate the server by attempting a simple search
    try {
      final testResults = await _searchServer(server, 'test', songsOnly: false)
          .timeout(const Duration(seconds: 10));
      // If we get here without exception, server is working
    } catch (e) {
      throw Exception('Server validation failed: $e');
    }

    _personalServers.add(server);
    await saveSettings();
    return true;
  }

  /// Remove a personal server by URL.
  Future<void> removePersonalServer(String url) async {
    _personalServers.removeWhere((s) => s.url == url);
    await saveSettings();
  }

  /// Start background instance discovery (delegates to instance manager).
  Future<void> startInstanceDiscovery() async {
    try {
      await MultiTierInstanceManager.instance.refreshInstances(force: true);
    } catch (e) {
      debugPrint('[ExtractorService] Instance discovery failed: $e');
    }
  }

  /// Resolve an artist name to a YouTube channel ID.
  Future<String?> resolveArtistId(String artistName) async {
    // Try YouTube Music InnerTube search
    try {
      final body = {
        'context': _ytMusicContext(),
        'query': artistName,
        'params': 'EgWKAQIIAWoKEAMQCBADEAE=',
      };
      final response = await _postInnerTube('search', body);
      if (response != null) {
        final contents = _extractSearchContents(response);
        if (contents != null && contents.isNotEmpty) {
          final firstItem = contents.first;
          final renderer = firstItem['musicTwoRowItemRenderer'] ??
              firstItem['musicResponsiveListItemRenderer'] ??
              firstItem['videoRenderer'];
          if (renderer != null) {
            final channelId = renderer['navigationEndpoint']?['browseEndpoint']?['browseId'] as String?;
            if (channelId != null && channelId.startsWith('UC')) {
              return channelId;
            }
            // Try to get from subtitle (artist link)
            final subtitle = renderer['subtitle'];
            if (subtitle is Map) {
              final runs = subtitle['runs'] as List<dynamic>?;
              if (runs != null) {
                for (final run in runs) {
                  if (run is Map && run['navigationEndpoint'] != null) {
                    final browseId = run['navigationEndpoint']?['browseEndpoint']?['browseId'] as String?;
                    if (browseId != null && browseId.startsWith('UC')) {
                      return browseId;
                    }
                  }
                }
              }
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[ExtractorService] resolveArtistId InnerTube failed: $e');
    }

    // Fallback: search Invidious
    final servers = await _getAvailablePersonalServers();
    for (final server in servers) {
      if (server.type == 'invidious') {
        try {
          final uri = Uri.parse('${server.url}/api/v1/search')
              .replace(queryParameters: {'q': artistName, 'type': 'channel'});
          final headers = <String, String>{};
          if (server.apiKey != null) headers['Authorization'] = server.apiKey!;
          final response = await _client.get(uri, headers: headers)
              .timeout(const Duration(seconds: 10));
          if (response.statusCode == 200) {
            final data = jsonDecode(response.body) as List<dynamic>?;
            if (data != null && data.isNotEmpty) {
              final authorId = data.first['authorId'] as String?;
              if (authorId != null) return authorId;
            }
          }
        } catch (e) {
          _applyCooldown(server.id);
        }
      }
    }

    return null;
  }

  // --- Search ---------------------------------------------------------------

  /// Search for tracks on YouTube Music (primary) + SoundCloud + fallbacks.
  ///
  /// Returns a list of [Track] objects. If [songsOnly] is true, filters to
  /// likely songs (duration 45s-15min, excludes podcasts/trailers/etc).
  Future<List<Track>> search(String query, {bool songsOnly = false}) async {
    final cacheKey = 'search|$query|$songsOnly';
    final cached = _searchCache[cacheKey];
    if (cached != null && !cached.isExpired) {
      return cached.results;
    }

    final results = <Track>[];

    // 1. YouTube Music InnerTube WEB_REMIX (primary)
    try {
      final ytResults = await _searchYouTubeMusic(query, songsOnly: songsOnly);
      results.addAll(ytResults);
    } catch (e) {
      debugPrint('[ExtractorService] YouTube Music search failed: $e');
    }

    // 2. SoundCloud
    if (results.length < 10) {
      try {
        final scResults = await _searchSoundCloud(query, songsOnly: songsOnly);
        results.addAll(scResults);
      } catch (e) {
        debugPrint('[ExtractorService] SoundCloud search failed: $e');
      }
    }

    // 3. Personal servers (Invidious/Piped/cobalt) as fallback
    if (results.isEmpty) {
      try {
        final personalResults = await _searchPersonalServers(query, songsOnly: songsOnly);
        results.addAll(personalResults);
      } catch (e) {
        debugPrint('[ExtractorService] Personal servers search failed: $e');
      }
    }

    // Deduplicate by ID+source
    final seen = <String>{};
    final unique = <Track>[];
    for (final track in results) {
      final key = '${track.source}|${track.id}';
      if (seen.add(key)) {
        unique.add(track);
      }
    }

    _searchCache[cacheKey] = _CachedSearch(unique, DateTime.now().add(_cacheTtl));
    return unique;
  }

  /// Search YouTube Music specifically (exposed for track matching).
  Future<List<Track>> searchYouTubeMusic(String query, {bool songsOnly = false}) async {
    final results = await _searchYouTubeMusic(query, songsOnly: songsOnly);
    return results;
  }

  /// Search SoundCloud specifically (exposed for track matching).
  Future<List<Track>> searchSoundCloud(String query, {bool songsOnly = false}) async {
    return _searchSoundCloud(query, songsOnly: songsOnly);
  }

  Future<List<Track>> _searchYouTubeMusic(String query, {bool songsOnly = false}) async {
    final body = {
      'context': _ytMusicContext(),
      'query': query,
      'params': 'EgWKAQIIAWoKEAMQCBADEAE=', // Music content filter
    };

    final response = await _postInnerTube('search', body);
    if (response == null) {
      return <Track>[];
    }

    final contents = _extractSearchContents(response);
    if (contents == null) {
      return <Track>[];
    }

    final tracks = <Track>[];
    for (final item in contents) {
      final track = _parseYouTubeMusicTrack(item);
      if (track != null) {
        if (!songsOnly || _isSongTrack(track)) {
          tracks.add(track);
        }
      }
    }
    return tracks;
  }

  Future<List<Track>> _searchSoundCloud(String query, {bool songsOnly = false}) async {
    if (soundCloudClientId.isEmpty) {
      // Try to load from secure storage
      soundCloudClientId = await _secrets.get(_soundCloudClientIdKey) ?? '';
    }
    if (soundCloudClientId.isEmpty) return <Track>[];

    final uri = Uri.parse('https://api-v2.soundcloud.com/search/tracks')
        .replace(queryParameters: {
      'q': query,
      'client_id': soundCloudClientId,
      'limit': '20',
    });

    final response = await _client.get(uri).timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) return <Track>[];

    final data = jsonDecode(response.body) as Map<String, dynamic>?;
    final collection = data?['collection'] as List<dynamic>?;
    if (collection == null) return <Track>[];

    return collection
        .whereType<Map<String, dynamic>>()
        .map((item) => _parseSoundCloudTrack(item))
        .whereType<Track>()
        .where((t) => !songsOnly || _isSongTrack(t))
        .toList();
  }

  Future<List<Track>> _searchPersonalServers(String query, {bool songsOnly = false}) async {
    final servers = await _getAvailablePersonalServers();
    if (servers.isEmpty) return <Track>[];

    for (final server in servers) {
      try {
        final tracks = await _searchServer(server, query, songsOnly: songsOnly);
        if (tracks.isNotEmpty) return tracks;
      } catch (e) {
        _applyCooldown(server.id);
        debugPrint('[ExtractorService] Personal server ${server.name} search failed: $e');
      }
    }
    return <Track>[];
  }

  // --- Artist Data ----------------------------------------------------------

  /// Fetch artist/channel metadata from YouTube Music.
  Future<Map<String, dynamic>> fetchArtist(String channelId) async {
    // Try YouTube Music InnerTube first
    try {
      final body = {
        'context': _ytMusicContext(),
        'browseId': 'UC$channelId', // Channel browse ID format
      };
      final response = await _postInnerTube('browse', body);
      if (response != null) {
        return _parseArtistMetadata(response);
      }
    } catch (e) {
      debugPrint('[ExtractorService] YouTube Music artist fetch failed: $e');
    }

    // Fallback to personal servers (Invidious)
    final servers = await _getAvailablePersonalServers();
    for (final server in servers) {
      if (server.type == 'invidious') {
        try {
          final uri = Uri.parse('${server.url}/api/v1/channels/$channelId');
          final headers = <String, String>{};
          if (server.apiKey != null) headers['Authorization'] = server.apiKey!;
          final response = await _client.get(uri, headers: headers)
              .timeout(const Duration(seconds: 10));
          if (response.statusCode == 200) {
            _lastWorkingInstance = server.name;
            return jsonDecode(response.body) as Map<String, dynamic>;
          }
        } catch (e) {
          _applyCooldown(server.id);
        }
      }
    }

    // Return minimal data
    return {'authorId': channelId, 'author': 'Unknown Artist'};
  }

  /// Fetch artist tracks from YouTube Music.
  Future<List<Track>> fetchArtistTracks(String channelId) async {
    // Try YouTube Music InnerTube first
    try {
      final body = {
        'context': _ytMusicContext(),
        'browseId': 'UC$channelId',
        'params': 'EgWKAQIIAWoKEAMQCBADEAE=', // Music filter
      };
      final response = await _postInnerTube('browse', body);
      if (response != null) {
        return _parseArtistTracks(response);
      }
    } catch (e) {
      debugPrint('[ExtractorService] YouTube Music artist tracks fetch failed: $e');
    }

    // Fallback to personal servers (Invidious)
    final servers = await _getAvailablePersonalServers();
    for (final server in servers) {
      if (server.type == 'invidious') {
        try {
          final uri = Uri.parse('${server.url}/api/v1/channels/$channelId/videos');
          final headers = <String, String>{};
          if (server.apiKey != null) headers['Authorization'] = server.apiKey!;
          final response = await _client.get(uri, headers: headers)
              .timeout(const Duration(seconds: 10));
          if (response.statusCode == 200) {
            _lastWorkingInstance = server.name;
            final data = jsonDecode(response.body) as List<dynamic>?;
            if (data != null) {
              return data
                  .whereType<Map<String, dynamic>>()
                  .map((item) => Track.fromInvidiousJson(item))
                  .where((t) => _isSongTrack(t))
                  .toList();
            }
          }
        } catch (e) {
          _applyCooldown(server.id);
        }
      }
    }

    return <Track>[];
  }

  Map<String, dynamic> _parseArtistMetadata(Map<String, dynamic> response) {
    final contents = response['contents'] as Map<String, dynamic>?;
    if (contents == null) return {};

    final header = contents['channelHeaderRenderer'];
    if (header == null) return {};

    return {
      'authorId': header['channelId'] ?? '',
      'author': _extractText(header['title']) ?? '',
      'avatar': _extractThumbnail(header['avatar']),
      'description': _extractText(header['description']),
      'subscriberCount': header['subscriberCountText'] ?? '',
    };
  }

  List<Track> _parseArtistTracks(Map<String, dynamic> response) {
    final tracks = <Track>[];
    final contents = response['contents'] as Map<String, dynamic>?;
    if (contents == null) return tracks;

    final singleColumn = contents['singleColumnBrowseResultsRenderer'];
    if (singleColumn == null) return tracks;

    final tabs = singleColumn['tabs'] as List<dynamic>?;
    if (tabs == null) return tracks;

    for (final tab in tabs) {
      final tabContent = tab['tabRenderer']?['content'];
      final sectionList = tabContent?['sectionListRenderer']?['contents'];
      if (sectionList is List) {
        for (final section in sectionList) {
          final musicShelf = section['musicShelfRenderer'];
          if (musicShelf != null) {
            final items = musicShelf['contents'] as List<dynamic>?;
            if (items != null) {
              for (final item in items) {
                final track = _parseYouTubeMusicTrack(item);
                if (track != null && _isSongTrack(track)) {
                  tracks.add(track);
                }
              }
            }
          }
        }
      }
    }
    return tracks;
  }

  // --- Playlist Resolution --------------------------------------------------

  /// Resolve a SoundCloud playlist/album by URL.
  Future<Map<String, dynamic>> resolveSoundCloudPlaylist(String url) async {
    if (soundCloudClientId.isEmpty) {
      soundCloudClientId = await _secrets.get(_soundCloudClientIdKey) ?? '';
    }
    if (soundCloudClientId.isEmpty) {
      throw StateError('SoundCloud client ID not configured');
    }

    final resolveUri = Uri.parse('https://api-v2.soundcloud.com/resolve')
        .replace(queryParameters: {
      'url': url,
      'client_id': soundCloudClientId,
    });

    final response = await _client.get(resolveUri).timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw StateError('Failed to resolve SoundCloud URL: ${response.statusCode}');
    }

    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// Resolve a YouTube/YouTube Music playlist by ID.
  Future<List<Map<String, dynamic>>> resolveYouTubePlaylist(
    String playlistId, {
    int page = 1,
  }) async {
    // Try personal servers first (Invidious)
    final servers = await _getAvailablePersonalServers();
    for (final server in servers) {
      if (server.type == 'invidious') {
        try {
          final items = await _fetchInvidiousPlaylistPage(server, playlistId, page);
          if (items.isNotEmpty) {
            _lastWorkingInstance = server.name;
            return items;
          }
        } catch (e) {
          _applyCooldown(server.id);
          debugPrint('[ExtractorService] Invidious playlist fetch failed: $e');
        }
      }
    }

    // Fallback to YouTube Music InnerTube
    try {
      final items = await _fetchYtMusicPlaylistPage(playlistId, page);
      _lastWorkingInstance = 'YouTube Music';
      return items;
    } catch (e) {
      debugPrint('[ExtractorService] YouTube Music playlist fetch failed: $e');
    }

    return <Map<String, dynamic>>[];
  }

  Future<List<Map<String, dynamic>>> _fetchInvidiousPlaylistPage(
    PersonalServer server,
    String playlistId,
    int page,
  ) async {
    final uri = Uri.parse('${server.url}/api/v1/playlists/$playlistId')
        .replace(queryParameters: {'page': page.toString()});

    final headers = <String, String>{};
    if (server.apiKey != null) headers['Authorization'] = server.apiKey!;

    final response = await _client.get(uri, headers: headers).timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) return <Map<String, dynamic>>[];

    final data = jsonDecode(response.body) as Map<String, dynamic>?;
    final videos = data?['videos'] as List<dynamic>?;
    if (videos == null) return <Map<String, dynamic>>[];

    return videos.whereType<Map<String, dynamic>>().toList();
  }

  Future<List<Map<String, dynamic>>> _fetchYtMusicPlaylistPage(
    String playlistId,
    int page,
  ) async {
    final body = {
      'context': _ytMusicContext(),
      'browseId': 'VL$playlistId', // Playlist browse ID format
      'params': 'EgWKAQIIAWoKEAMQCBADEAE=',
    };

    final response = await _postInnerTube('browse', body);
    if (response == null) return <Map<String, dynamic>>[];

    final contents = response['contents'] as Map<String, dynamic>?;
    if (contents == null) return <Map<String, dynamic>>[];

    final singleColumn = contents['singleColumnBrowseResultsRenderer'];
    if (singleColumn == null) return <Map<String, dynamic>>[];

    final tabs = singleColumn['tabs'] as List<dynamic>?;
    if (tabs == null) return <Map<String, dynamic>>[];

    final items = <Map<String, dynamic>>[];
    for (final tab in tabs) {
      final tabContent = tab['tabRenderer']?['content'];
      final sectionList = tabContent?['sectionListRenderer']?['contents'];
      if (sectionList is List) {
        for (final section in sectionList) {
          final musicShelf = section['musicShelfRenderer'];
          if (musicShelf != null) {
            final contents = musicShelf['contents'] as List<dynamic>?;
            if (contents != null) {
              for (final item in contents) {
                if (item is Map<String, dynamic>) {
                  items.add(item);
                }
              }
            }
          }
        }
      }
    }
    return items;
  }

  // --- Stream Resolution ----------------------------------------------------

  /// Resolve a playable stream URL for the given track.
  ///
  /// Priority: YouTube Music InnerTube (Opus itag 251 → AAC itag 140) →
  /// Personal servers (Invidious/Piped/cobalt) → SoundCloud.
  Future<String> resolveStreamUrl(Track track) async {
    final cacheKey = _streamCacheKey(track.source, track.id, quality);

    // 1. Memory cache hit.
    final cached = _streamCache[cacheKey];
    if (cached != null && !cached.isExpired) {
      return cached.url;
    }

    // 2. Disk cache hit.
    final diskCached = await _readStreamDiskCache(cacheKey);
    if (diskCached != null) {
      _streamCache[cacheKey] = _CachedStream(diskCached, DateTime.now().add(_streamTtl));
      return diskCached;
    }

    String? streamUrl;

    // 3. YouTube Music InnerTube (primary for YouTube tracks)
    if (track.source == 'youtube' || track.source == 'youtube_music') {
      try {
        streamUrl = await _resolveYouTubeMusicStream(track.id);
      } catch (e) {
        debugPrint('[ExtractorService] YouTube Music stream resolve failed: $e');
      }
    }

    // 4. Personal servers fallback (parallel race with budget)
    if (streamUrl == null) {
      final servers = await _getAvailablePersonalServers();
      if (servers.isNotEmpty) {
        streamUrl = await _raceResolveServers(servers, track);
      }
    }

    // 5. SoundCloud direct
    if (streamUrl == null && track.source == 'soundcloud') {
      try {
        streamUrl = await _resolveSoundCloudStream(track.id);
      } catch (e) {
        debugPrint('[ExtractorService] SoundCloud stream resolve failed: $e');
      }
    }

    if (streamUrl == null) {
      throw StateError('No playable stream found for ${track.id} (${track.source})');
    }

    // Cache the winner in both memory and disk.
    _streamCache[cacheKey] = _CachedStream(streamUrl, DateTime.now().add(_streamTtl));
    await _writeStreamDiskCache(cacheKey, streamUrl);
    return streamUrl;
  }

  /// Race multiple personal servers concurrently with a budget.
  Future<String?> _raceResolveServers(
    List<PersonalServer> servers,
    Track track,
  ) async {
    final completer = Completer<String?>();
    final active = <Future<void>>[];

    for (final server in servers) {
      active.add(
        _resolveServerStream(server, track).then((url) {
          if (!completer.isCompleted && url != null) {
            completer.complete(url);
          }
        }).catchError((_) {
          // Ignore individual failures; completer handles first success.
        }),
      );
    }

    // Budget: wait up to _candidateResolveBudget for first success.
    final budgetTimer = Timer(_candidateResolveBudget, () {
      if (!completer.isCompleted) {
        completer.complete(null);
      }
    });

    try {
      return await completer.future;
    } finally {
      budgetTimer.cancel();
      // Let other requests finish in background (fire-and-forget).
    }
  }

  /// Alias for [resolveStreamUrl] for backward compatibility.
  Future<String> getStreamUrl(Track track) => resolveStreamUrl(track);

  Future<String?> _resolveYouTubeMusicStream(String videoId) async {
    final body = {
      'context': _ytMusicContext(),
      'videoId': videoId,
      'playbackContext': {
        'contentPlaybackContext': {
          'html5Preference': 'HTML5_PREF_WANTS',
          'signatureTimestamp': (DateTime.now().millisecondsSinceEpoch / 1000).round().toString(),
        },
      },
      'params': 'gAAA', // Music player params
    };

    final response = await _postInnerTube('player', body);
    if (response == null) return null;

    final streamingData = response['streamingData'] as Map<String, dynamic>?;
    if (streamingData == null) return null;

    // Extract audio-only adaptive formats (skip progressive/video formats)
    final adaptiveFormats = (streamingData['adaptiveFormats'] as List<dynamic>?) ?? <dynamic>[];
    final audioFormats = adaptiveFormats
        .whereType<Map<String, dynamic>>()
        .where((f) => (f['mimeType'] as String? ?? '').startsWith('audio/'))
        .toList();

    if (audioFormats.isEmpty) return null;

    // Pre-filter by quality setting to avoid sorting unwanted formats
    final qualityFiltered = _filterByQuality(audioFormats);
    if (qualityFiltered.isEmpty) return null;

    // Pre-compute bitrate once per format for sorting efficiency
    final formatsWithMeta = qualityFiltered.map((f) {
      final itag = (f['itag'] as num?)?.toInt() ?? 0;
      final bitrate = (f['bitrate'] as num?)?.toInt() ?? 0;
      final rank = _formatRank(itag);
      return _FormatCandidate(f, itag, bitrate, rank);
    }).toList();

    // Sort by rank desc, then bitrate desc
    formatsWithMeta.sort((a, b) {
      if (a.rank != b.rank) return b.rank.compareTo(a.rank);
      return b.bitrate.compareTo(a.bitrate);
    });

    // Try each candidate: direct URL first, then signature cipher, then n-parameter
    for (final candidate in formatsWithMeta) {
      final format = candidate.format;

      // 1. Direct URL (no signature)
      final url = format['url'] as String?;
      if (url != null && url.isNotEmpty) {
        return url;
      }

      // 2. Signature cipher (pre-signed 's' or 'sig' parameter)
      final cipher = format['signatureCipher'] as String?;
      if (cipher != null && cipher.isNotEmpty) {
        final params = Uri.splitQueryString(cipher);
        final sigUrl = params['url'];
        final sig = params['s'] ?? params['sig'];
        if (sigUrl != null && sig != null) {
          return '$sigUrl&sig=$sig';
        }
      }

      // 3. n-parameter (requires JS descrambling) - attempt with extracted player
      final nParam = format['n'] as String?;
      if (nParam != null && nParam.isNotEmpty) {
        final descrambled = await _descrambleSignature(videoId, nParam, format);
        if (descrambled != null) return descrambled;
      }
    }
    return null;
  }

  /// Filter formats by current quality setting.
  List<Map<String, dynamic>> _filterByQuality(List<Map<String, dynamic>> formats) {
    switch (quality) {
      case AudioQuality.auto:
      case AudioQuality.high:
        return formats; // All formats
      case AudioQuality.medium:
        // Cap at ~128kbps (AAC 140, Opus 250/249)
        return formats.where((f) {
          final bitrate = (f['bitrate'] as num?)?.toInt() ?? 0;
          return bitrate <= 160000;
        }).toList();
      case AudioQuality.low:
        // Cap at ~70kbps (Opus 250)
        return formats.where((f) {
          final bitrate = (f['bitrate'] as num?)?.toInt() ?? 0;
          return bitrate <= 80000;
        }).toList();
      case AudioQuality.dataSaver:
        // Lowest Opus only (itag 249 ~50kbps)
        return formats.where((f) => (f['itag'] as num?)?.toInt() == 249).toList();
    }
  }

  /// Attempt to descramble n-parameter signature using cached player JS.
  Future<String?> _descrambleSignature(String videoId, String nParam, Map<String, dynamic> format) async {
    try {
      // Extract base URL (without signature)
      final cipher = format['signatureCipher'] as String?;
      if (cipher == null) return null;

      final params = Uri.splitQueryString(cipher);
      final baseUrl = params['url'];
      if (baseUrl == null) return null;

      // Get or fetch player JS transformation function
      final transformFn = await _getPlayerTransformFunction();
      if (transformFn == null) {
        debugPrint('[ExtractorService] No player JS transform function available');
        return null;
      }

      // Apply transformation to n-parameter
      final signature = _applyTransform(transformFn, nParam);
      if (signature == null) {
        debugPrint('[ExtractorService] Transform returned null for n-param');
        return null;
      }

      return '$baseUrl&sig=$signature';
    } catch (e) {
      debugPrint('[ExtractorService] n-parameter descramble failed: $e');
      return null;
    }
  }

  /// Get the player JS signature transformation function.
  /// Returns the function body as a string that can be evaluated.
  Future<String?> _getPlayerTransformFunction() async {
    // Check cache
    if (_playerJsCache != null && !_playerJsCache!.isExpired) {
      return _playerJsCache!.transformFunctionBody;
    }

    try {
      // 1. Get player JS URL from embed page
      final jsUrl = await _extractPlayerJsUrl();
      if (jsUrl == null) return null;

      // 2. Fetch player JS
      final jsResponse = await _client.get(Uri.parse(jsUrl)).timeout(const Duration(seconds: 10));
      if (jsResponse.statusCode != 200) return null;
      final jsContent = jsResponse.body;

      // 3. Extract the signature transformation function
      final transformBody = _extractTransformFunction(jsContent);
      if (transformBody == null) return null;

      // 4. Cache it
      _playerJsCache = _PlayerJsCache(jsUrl, transformBody, DateTime.now().add(_playerJsCacheTtl));
      return transformBody;
    } catch (e) {
      debugPrint('[ExtractorService] Failed to get player JS transform: $e');
      return null;
    }
  }

  /// Extract player JS URL from YouTube embed page.
  Future<String?> _extractPlayerJsUrl() async {
    try {
      // Try the embed page first (lighter than full watch page)
      final response = await _client
          .get(Uri.parse('https://www.youtube.com/embed/dQw4w9WgXcQ'))
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return null;

      // Find player JS URL in the HTML
      // Pattern: /s/player/.../player_ias.vflset/.../base.js
      final regex = RegExp(r'"/s/player/[^"]+/base\.js"');
      final match = regex.firstMatch(response.body);
      if (match != null) {
        final jsPath = match.group(0)!.replaceAll('"', '');
        return 'https://www.youtube.com$jsPath';
      }

      // Fallback: try to find in ytcfg
      final ytcfgRegex = RegExp(r'ytcfg\.set\(({.+?})\);', dotAll: true);
      final ytcfgMatch = ytcfgRegex.firstMatch(response.body);
      if (ytcfgMatch != null) {
        // Parse the config to find PLAYER_JS_URL
        // This is complex; simplified for now
      }

      return null;
    } catch (e) {
      debugPrint('[ExtractorService] Failed to extract player JS URL: $e');
      return null;
    }
  }

  /// Extract the signature transformation function from player JS.
  /// Based on yt-dlp's extract_signature_transformation logic.
  String? _extractTransformFunction(String jsContent) {
    try {
      // Find the function that transforms the signature
      // Pattern: var $a=function(a){...}; or function $a(a){...}
      // The function name is typically a single character like 'a', 'b', 'c'
      
      // First, find the function that does the transformation
      // Look for: a.split("") or a=a.split("")
      final splitRegex = RegExp(r'(\w+)\.split\(""\)');
      final splitMatch = splitRegex.firstMatch(jsContent);
      if (splitMatch == null) return null;

      // The variable name that gets split (e.g., 'a' in 'a.split("")')
      final varName = splitMatch.group(1);
      if (varName == null) return null;

      // Find the function that operates on this variable
      // Pattern: function $name($varName){...} or var $name=function($varName){...}
      // The function name is typically 1-2 chars
      final funcRegex = RegExp(
        r'(?:function\s+(\w{1,2})\s*\(\s*' + varName + r'\s*\)|' +
        r'var\s+(\w{1,2})\s*=\s*function\s*\(\s*' + varName + r'\s*\))' +
        r'\s*\{([\s\S]*?)\n\s*\}',
      );
      final funcMatch = funcRegex.firstMatch(jsContent);
      if (funcMatch == null) return null;

      // The function name is in group 1 or 2
      final funcName = funcMatch.group(1) ?? funcMatch.group(2);
      final funcBody = funcMatch.group(3);
      if (funcName == null || funcBody == null) return null;

      // Now we need to extract the operations inside the function
      // They typically look like: a=a.reverse(); a=a.slice(2); a=a.swap(0,1);
      // We'll parse the operations and return them as a structured string
      // that our _applyTransform can execute
      
      return _parseTransformOperations(funcBody, varName);
    } catch (e) {
      debugPrint('[ExtractorService] Failed to extract transform function: $e');
      return null;
    }
  }

  /// Parse the transformation operations from the JS function body.
  /// Returns a JSON-like string of operations that _applyTransform can execute.
  String? _parseTransformOperations(String funcBody, String varName) {
    try {
      final operations = <Map<String, dynamic>>[];
      
      // Match patterns like:
      // a.reverse()
      // a.slice(2)
      // a.splice(0, 2)
      // a.swap(0, 1)  (custom, usually defined elsewhere)
      // a=a.reverse() 
      // varName=varName.method(args)
      
      // Find all method calls on the variable
      // Pattern: varName.method(args) or varName = varName.method(args)
      final methodRegex = RegExp(
        varName + r'\s*(?:=\s*)?' + varName + r'\.(\w+)\(([^)]*)\)',
      );
      
      for (final match in methodRegex.allMatches(funcBody)) {
        final method = match.group(1);
        final argsStr = match.group(2) ?? '';
        final args = argsStr.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
        
        operations.add({
          'op': method,
          'args': args,
        });
      }

      if (operations.isEmpty) return null;

      // Convert to JSON string for storage
      return jsonEncode(operations);
    } catch (e) {
      debugPrint('[ExtractorService] Failed to parse transform operations: $e');
      return null;
    }
  }

  /// Apply the transformation operations to the n-parameter.
  String? _applyTransform(String transformJson, String nParam) {
    try {
      final operations = jsonDecode(transformJson) as List<dynamic>;
      
      List<String> chars = nParam.split('');
      
      for (final opMap in operations) {
        final op = opMap['op'] as String;
        final args = (opMap['args'] as List<dynamic>).cast<String>();
        
        switch (op) {
          case 'reverse':
            chars = chars.reversed.toList();
            break;
          case 'slice':
            if (args.isNotEmpty) {
              final start = int.tryParse(args[0]) ?? 0;
              chars = start >= 0 ? chars.skip(start).toList() : chars.take(chars.length + start).toList();
            }
            break;
          case 'splice':
            if (args.length >= 2) {
              final start = int.tryParse(args[0]) ?? 0;
              final count = int.tryParse(args[1]) ?? 0;
              if (start >= 0 && start < chars.length) {
                chars.removeRange(start, (start + count).clamp(0, chars.length));
              }
            }
            break;
          case 'swap':
            if (args.length >= 2) {
              final i = int.tryParse(args[0]) ?? 0;
              final j = int.tryParse(args[1]) ?? 0;
              if (i >= 0 && i < chars.length && j >= 0 && j < chars.length) {
                final temp = chars[i];
                chars[i] = chars[j];
                chars[j] = temp;
              }
            }
            break;
          default:
            debugPrint('[ExtractorService] Unknown transform op: $op');
            return null;
        }
      }
      
      return chars.join('');
    } catch (e) {
      debugPrint('[ExtractorService] Transform application failed: $e');
      return null;
    }
  }

  int _formatRank(int itag) {
    // Higher = more preferred
    switch (itag) {
      case 251: return 100; // Opus ~160kbps
      case 250: return 90;  // Opus ~70kbps
      case 249: return 80;  // Opus ~50kbps
      case 140: return 70;  // AAC ~128kbps
      case 256: return 60;  // AAC ~192kbps
      case 258: return 50;  // AAC ~384kbps
      default: return 0;
    }
  }

  // --- Related Tracks (Smart DJ) --------------------------------------------

  /// Get related tracks for a given track (YouTube Music "Related" endpoint).
  ///
  /// Used by Smart DJ for auto-suggestions.
  Future<List<Track>> getRelated(Track track, {int limit = 20}) async {
    if (track.source != 'youtube' && track.source != 'youtube_music') {
      return _getRelatedFallback(track, limit: limit);
    }

    // InnerTube browse VRD endpoint currently returns 400 (API change).
    // Use fallback directly to avoid error spam.
    return _getRelatedFallback(track, limit: limit);
  }

  Future<List<Track>> _getRelatedFallback(Track track, {int limit = 20}) async {
    // Fallback: search for same artist
    final results = await search('${track.artist} song', songsOnly: true);
    return results
        .where((t) => t.id != track.id)
        .take(limit)
        .toList();
  }

  // --- Helper Methods -------------------------------------------------------

  /// Check if a track is likely a song (not podcast, trailer, etc).
  bool isSongTrack(Track track) => _isSongTrack(track);

  bool _isSongTrack(Track track) {
    final title = track.title.toLowerCase();
    final artist = track.artist.toLowerCase();
    const notSongs = [
      'trailer', 'teaser', 'tutorial', 'podcast', 'interview', 'reaction',
      'review', 'shorts', 'vlog', 'commentary', 'behind the scenes',
      'making of', 'compilation', 'full album', 'complete album',
      'greatest hits', 'best of', 'nonstop', 'continuous', '1 hour',
      '2 hour', 'hour mix', 'playlist', 'livestream', 'mixed by',
    ];
    if (notSongs.any(title.contains)) return false;
    // Allow unknown duration (0) but require reasonable bounds if known
    final dur = track.duration.inSeconds;
    return (dur == 0 || (dur >= 45 && dur <= 900)); // 0 = unknown, otherwise 45s-15min
  }

  // --- InnerTube Helpers ----------------------------------------------------

  Map<String, dynamic> _ytMusicContext() => {
        'client': {
          'clientName': _ytMusicClientName,
          'clientVersion': _ytMusicClientVersion,
          'hl': 'en',
          'gl': 'US',
          'utcOffsetMinutes': 0,
          'deviceMake': 'Google',
          'deviceModel': 'Pixel 7',
          'userAgent': 'Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36',
          'clientFormFactor': 'UNKNOWN_FORM_FACTOR',
        },
        'user': {'lockedSafetyMode': false},
        'request': {'useSsl': true, 'internalExperimentFlags': []},
      };

  Future<Map<String, dynamic>?> _postInnerTube(String endpoint, Map<String, dynamic> body) async {
    final uri = Uri.parse('$_ytMusicBaseUrl/$endpoint?key=$_ytMusicApiKey');
    final headers = {
      'Content-Type': 'application/json',
      'User-Agent': 'Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36',
      'Origin': 'https://music.youtube.com',
      'Referer': 'https://music.youtube.com/',
      'X-Goog-Api-Key': _ytMusicApiKey,
      'X-YouTube-Client-Name': '67',
      'X-YouTube-Client-Version': _ytMusicClientVersion,
      'X-Forwarded-For': randomIp(),
      'X-Real-IP': randomIp(),
    };

    final response = await _client
        .post(uri, headers: headers, body: jsonEncode(body))
        .timeout(const Duration(seconds: 15));

    if (response.statusCode != 200) {
      debugPrint('[ExtractorService] InnerTube $endpoint failed: ${response.statusCode} ${response.body}');
      return null;
    }

    return jsonDecode(response.body) as Map<String, dynamic>?;
  }

  dynamic _extractSearchContents(Map<String, dynamic> response) {
    // Navigate the complex InnerTube search response structure
    final contents = response['contents'];
    if (contents == null) return null;

    final tabbed = contents['tabbedSearchResultsRenderer'];
    if (tabbed != null) {
      final tabs = tabbed['tabs'] as List<dynamic>?;
      if (tabs != null && tabs.isNotEmpty) {
        final tabContent = tabs[0]['tabRenderer']?['content'];
        final sectionList = tabContent?['sectionListRenderer']?['contents'];
        if (sectionList is List) {
          final allItems = <dynamic>[];
          for (final section in sectionList) {
            final musicShelf = section['musicShelfRenderer'];
            if (musicShelf != null) {
              final shelfContents = musicShelf['contents'] as List<dynamic>?;
              if (shelfContents != null) allItems.addAll(shelfContents);
            }
            final musicCardShelf = section['musicCardShelfRenderer'];
            if (musicCardShelf != null) {
              final cardContents = musicCardShelf['contents'] as List<dynamic>?;
              if (cardContents != null) allItems.addAll(cardContents);
            }
            final itemSection = section['itemSectionRenderer']?['contents'];
            if (itemSection is List) {
              allItems.addAll(itemSection);
            }
          }
          if (allItems.isNotEmpty) return allItems;
        }
      }
    }
    return null;
  }

  Track? _parseYouTubeMusicTrack(dynamic item) {
    final itemMap = item as Map<dynamic, dynamic>?;
    
    final renderer = itemMap?['musicTwoRowItemRenderer'] ??
        itemMap?['musicResponsiveListItemRenderer'] ??
        itemMap?['musicCardShelfRenderer'] ??
        itemMap?['videoRenderer'];
    if (renderer == null) {
      return null;
    }
    final rendererMap = renderer as Map<dynamic, dynamic>;

    String? videoId;
    String? title;
    String? artist;
    String? artistId;
    String? artworkUrl;
    int? durationSeconds;

    // The rendererMap IS the renderer content directly.
    // Determine renderer type by checking for characteristic keys.
    if (rendererMap.containsKey('fixedColumns') && rendererMap.containsKey('subtitle')) {
      // musicTwoRowItemRenderer
      final r = rendererMap;
      videoId = r['navigationEndpoint']?['watchEndpoint']?['videoId'] as String?;
      title = _extractText(r['title']);
      artist = _extractText(r['subtitle']?['runs']?[0]);
      artworkUrl = _extractThumbnail(r['thumbnail']);
      durationSeconds = _parseDuration(_extractText(r['fixedColumns']?[0]?['musicFixedColumnItemRenderer']?['text']));
    } else if (rendererMap.containsKey('flexColumns') && rendererMap.containsKey('navigationEndpoint')) {
      // musicResponsiveListItemRenderer
      final r = rendererMap;
      videoId = r['navigationEndpoint']?['watchEndpoint']?['videoId'] as String?;
      
      // Title is in flexColumns[0], not r['title'] (which is undefined for this renderer)
      final flexColumns = r['flexColumns'] as List<dynamic>?;
      if (flexColumns != null && flexColumns.isNotEmpty) {
        
        if (flexColumns.length >= 1) {
          final flexCol0 = flexColumns[0]['musicResponsiveListItemFlexColumnRenderer'];
          final text0 = flexCol0?['text'];
          title = _extractText(text0);
        }
        
        if (flexColumns.length > 1) {
          final flexCol1 = flexColumns[1]['musicResponsiveListItemFlexColumnRenderer'];
          final text1 = flexCol1?['text'];
          final artistFull = _extractText(text1);
          // artistFull format: "Video • ArtistName • 1.4M views"
          if (artistFull != null) {
            final parts = artistFull.split(' • ');
            if (parts.length >= 3) {
              artist = parts[1]; // "Video • MusicSeasin • 1.4M views" -> "MusicSeasin"
            } else if (parts.length == 2) {
              artist = parts[1];
            } else {
              artist = artistFull;
            }
          }
        }
      }
      
      artworkUrl = _extractThumbnail(r['thumbnail']);
      durationSeconds = _parseDuration(_extractText(r['fixedColumns']?[0]?['musicFixedColumnItemRenderer']?['text']));
    } else if (rendererMap.containsKey('videoId') && rendererMap.containsKey('ownerText')) {
      // videoRenderer
      final r = rendererMap;
      videoId = r['videoId'] as String?;
      title = _extractText(r['title']);
      artist = _extractText(r['ownerText']?['runs']?[0]);
      artworkUrl = _extractThumbnail(r['thumbnail']);
      durationSeconds = _parseDuration(_extractText(r['lengthText']));
    }

    if (videoId == null || title == null) return null;

    return Track(
      id: videoId,
      source: 'youtube',
      title: title,
      artist: artist ?? 'Unknown Artist',
      artistId: artistId ?? '',
      artworkUrl: artworkUrl,
      duration: Duration(seconds: durationSeconds ?? 0),
    );
  }

  List<Track> _parseRelatedTracks(Map<String, dynamic> response) {
    final tracks = <Track>[];
    final contents = response['contents'] as Map<String, dynamic>?;
    if (contents == null) return tracks;

    final singleColumn = contents['singleColumnBrowseResultsRenderer'];
    if (singleColumn == null) return tracks;

    final tabs = singleColumn['tabs'] as List<dynamic>?;
    if (tabs == null) return tracks;

    for (final tab in tabs) {
      final tabContent = tab['tabRenderer']?['content'];
      final sectionList = tabContent?['sectionListRenderer']?['contents'];
      if (sectionList is List) {
        for (final section in sectionList) {
          final musicShelf = section['musicShelfRenderer'];
          if (musicShelf != null) {
            final items = musicShelf['contents'] as List<dynamic>?;
            if (items != null) {
              for (final item in items) {
                final track = _parseYouTubeMusicTrack(item);
                if (track != null && _isSongTrack(track)) {
                  tracks.add(track);
                }
              }
            }
          }
        }
      }
    }
    return tracks;
  }

  // --- SoundCloud Parsing ---------------------------------------------------

  Track? _parseSoundCloudTrack(Map<String, dynamic> item) {
    final id = item['id']?.toString();
    final title = item['title'] as String?;
    final user = item['user'] as Map<String, dynamic>?;
    final artist = user?['username'] as String?;
    final artworkUrl = item['artwork_url'] as String? ?? user?['avatar_url'] as String?;
    final durationMs = item['duration'] as num?;

    if (id == null || title == null) return null;

    return Track(
      id: id,
      source: 'soundcloud',
      title: title,
      artist: artist ?? 'Unknown Artist',
      artworkUrl: artworkUrl,
      duration: Duration(milliseconds: durationMs?.toInt() ?? 0),
    );
  }

  Future<String?> _resolveSoundCloudStream(String trackId) async {
    if (soundCloudClientId.isEmpty) {
      soundCloudClientId = await _secrets.get(_soundCloudClientIdKey) ?? '';
    }
    if (soundCloudClientId.isEmpty) return null;

    final uri = Uri.parse('https://api-v2.soundcloud.com/tracks/$trackId')
        .replace(queryParameters: {'client_id': soundCloudClientId});

    final response = await _client.get(uri).timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) return null;

    final data = jsonDecode(response.body) as Map<String, dynamic>?;
    final media = data?['media'] as Map<String, dynamic>?;
    if (media == null) return null;

    // Prefer progressive transcodings (direct stream)
    final transcodings = media['transcodings'] as List<dynamic>?;
    if (transcodings != null) {
      for (final t in transcodings) {
        final format = t['format'] as Map<String, dynamic>?;
        final protocol = format?['protocol'] as String?;
        if (protocol == 'progressive') {
          final url = t['url'] as String?;
          if (url != null) {
            final streamResp = await _client.get(Uri.parse('$url?client_id=$soundCloudClientId'));
            if (streamResp.statusCode == 200) {
              final streamData = jsonDecode(streamResp.body) as Map<String, dynamic>?;
              return streamData?['url'] as String?;
            }
          }
        }
      }
    }
    return null;
  }

  // --- Personal Servers -----------------------------------------------------

  Future<List<PersonalServer>> _getAvailablePersonalServers() async {
    final now = DateTime.now();
    return _personalServers
        .where((s) {
          final cooldown = _personalCooldowns[s.id];
          return cooldown == null || now.isAfter(cooldown);
        })
        .toList();
  }

  void _applyCooldown(String serverId) {
    _personalCooldowns[serverId] = DateTime.now().add(_personalServerCooldown);
  }

  Future<List<Track>> _searchServer(PersonalServer server, String query, {bool songsOnly = false}) async {
    switch (server.type) {
      case 'invidious':
        return _searchInvidious(server, query, songsOnly: songsOnly);
      case 'piped':
        return _searchPiped(server, query, songsOnly: songsOnly);
      case 'cobalt':
        return _searchCobalt(server, query, songsOnly: songsOnly);
      default:
        return <Track>[];
    }
  }

  Future<List<Track>> _searchInvidious(PersonalServer server, String query, {bool songsOnly = false}) async {
    final uri = Uri.parse('${server.url}/api/v1/search')
        .replace(queryParameters: {'q': query, 'type': 'video', 'page': '1'});

    final headers = <String, String>{};
    if (server.apiKey != null) headers['Authorization'] = server.apiKey!;

    final response = await _client.get(uri, headers: headers).timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) return <Track>[];

    final data = jsonDecode(response.body) as List<dynamic>?;
    if (data == null) return <Track>[];

    return data
        .whereType<Map<String, dynamic>>()
        .map((item) => Track.fromInvidiousJson(item))
        .where((t) => !songsOnly || _isSongTrack(t))
        .toList();
  }

  Future<List<Track>> _searchPiped(PersonalServer server, String query, {bool songsOnly = false}) async {
    final uri = Uri.parse('${server.url}/api/v1/search')
        .replace(queryParameters: {'q': query, 'type': 'video'});

    final headers = <String, String>{};
    if (server.apiKey != null) headers['Authorization'] = server.apiKey!;

    final response = await _client.get(uri, headers: headers).timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) return <Track>[];

    final data = jsonDecode(response.body) as Map<String, dynamic>?;
    final items = data?['items'] as List<dynamic>?;
    if (items == null) return <Track>[];

    return items
        .whereType<Map<String, dynamic>>()
        .map((item) {
          final id = item['id'] as String?;
          final title = item['title'] as String?;
          final channel = item['channel'] as Map<String, dynamic>?;
          final artist = channel?['name'] as String?;
          final thumbnails = item['thumbnails'] as List<dynamic>?;
          final artworkUrl = thumbnails?.isNotEmpty == true
              ? (thumbnails!.last['url'] as String?)
              : null;
          final duration = item['duration'] as num?;

          if (id == null || title == null) return null;

          return Track(
            id: id,
            source: 'youtube',
            title: title,
            artist: artist ?? 'Unknown Artist',
            artworkUrl: artworkUrl,
            duration: Duration(seconds: duration?.toInt() ?? 0),
          );
        })
        .whereType<Track>()
        .where((t) => !songsOnly || _isSongTrack(t))
        .toList();
  }

  Future<List<Track>> _searchCobalt(PersonalServer server, String query, {bool songsOnly = false}) async {
    // Cobalt doesn't have search, return empty
    return <Track>[];
  }

  Future<String?> _resolveServerStream(PersonalServer server, Track track) async {
    switch (server.type) {
      case 'invidious':
        return _resolveInvidiousStream(server, track);
      case 'piped':
        return _resolvePipedStream(server, track);
      case 'cobalt':
        return _resolveCobaltStream(server, track);
      default:
        return null;
    }
  }

  Future<String?> _resolveInvidiousStream(PersonalServer server, Track track) async {
    final uri = Uri.parse('${server.url}/api/v1/videos/${track.id}');
    final headers = <String, String>{};
    if (server.apiKey != null) headers['Authorization'] = server.apiKey!;

    final response = await _client.get(uri, headers: headers).timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) return null;

    final data = jsonDecode(response.body) as Map<String, dynamic>?;
    final formats = data?['adaptiveFormats'] as List<dynamic>?;
    if (formats == null) return null;

    // Prefer audio-only formats
    final audioFormats = formats
        .whereType<Map<String, dynamic>>()
        .where((f) => f['type']?.toString().startsWith('audio/') == true)
        .toList();

    if (audioFormats.isEmpty) return null;

    // Sort by bitrate descending
    audioFormats.sort((a, b) {
      final aBitrate = (a['bitrate'] as num?)?.toInt() ?? 0;
      final bBitrate = (b['bitrate'] as num?)?.toInt() ?? 0;
      return bBitrate.compareTo(aBitrate);
    });

    return audioFormats.first['url'] as String?;
  }

  Future<String?> _resolvePipedStream(PersonalServer server, Track track) async {
    final uri = Uri.parse('${server.url}/api/v1/streams/${track.id}');
    final headers = <String, String>{};
    if (server.apiKey != null) headers['Authorization'] = server.apiKey!;

    final response = await _client.get(uri, headers: headers).timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) return null;

    final data = jsonDecode(response.body) as Map<String, dynamic>?;
    final audioStreams = data?['audioStreams'] as List<dynamic>?;
    if (audioStreams == null || audioStreams.isEmpty) return null;

    // Sort by bitrate descending
    audioStreams.sort((a, b) {
      final aBitrate = (a['bitrate'] as num?)?.toInt() ?? 0;
      final bBitrate = (b['bitrate'] as num?)?.toInt() ?? 0;
      return bBitrate.compareTo(aBitrate);
    });

    return audioStreams.first['url'] as String?;
  }

  Future<String?> _resolveCobaltStream(PersonalServer server, Track track) async {
    final uri = Uri.parse('${server.url}/api/json')
        .replace(queryParameters: {
      'url': 'https://www.youtube.com/watch?v=${track.id}',
      'vCodec': 'none',
      'aFormat': 'opus',
      'isAudioOnly': 'true',
    });

    final response = await _client.post(uri).timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) return null;

    final data = jsonDecode(response.body) as Map<String, dynamic>?;
    final status = data?['status'] as String?;
    if (status != 'success') return null;

    return data?['url'] as String?;
  }

  // --- Utility --------------------------------------------------------------

  String? _extractText(dynamic node) {
    if (node == null) return null;
    if (node is String) return node;
    if (node is Map && node['simpleText'] != null) return node['simpleText'] as String;
    if (node is Map && node['runs'] is List) {
      final runs = node['runs'] as List;
      return runs
          .whereType<Map>()
          .map((r) => r['text'] as String?)
          .whereType<String>()
          .join();
    }
    return null;
  }

  String? _extractThumbnail(dynamic thumbnail) {
    if (thumbnail == null) return null;
    final thumbs = thumbnail['thumbnails'] as List<dynamic>?;
    if (thumbs == null || thumbs.isEmpty) return null;
    // Prefer highest resolution
    thumbs.sort((a, b) {
      final aW = (a['width'] as num?)?.toInt() ?? 0;
      final aH = (a['height'] as num?)?.toInt() ?? 0;
      final bW = (b['width'] as num?)?.toInt() ?? 0;
      final bH = (b['height'] as num?)?.toInt() ?? 0;
      return (bW * bH).compareTo(aW * aH);
    });
    return thumbs.first['url'] as String?;
  }

  int _parseDuration(String? text) {
    if (text == null) return 0;
    final parts = text.split(':').reversed.toList();
    int seconds = 0;
    if (parts.isNotEmpty) seconds += int.tryParse(parts[0]) ?? 0;
    if (parts.length > 1) seconds += (int.tryParse(parts[1]) ?? 0) * 60;
    if (parts.length > 2) seconds += (int.tryParse(parts[2]) ?? 0) * 3600;
    return seconds;
  }

  // --- Lifecycle ------------------------------------------------------------

  void dispose() {
    _busyRetryController.close();
    _client.close();
    _searchCache.clear();
    _streamCache.clear();
  }
}

/// Parse YouTube/Invidious search response body into track items.
List<Map<String, dynamic>> parseYouTubeSearch(String body) {
  try {
    final data = jsonDecode(body);
    if (data is List) return data.whereType<Map<String, dynamic>>().toList();
    if (data is Map) {
      final items = data['items'] as List<dynamic>?;
      if (items != null) return items.whereType<Map<String, dynamic>>().toList();
    }
  } catch (_) {
    // Invalid JSON
  }
  return <Map<String, dynamic>>[];
}