import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/track.dart';

/// Quality preference passed through to stream resolution.
enum AudioQuality { auto, high, dataSaver }

/// Thrown when the extractor cannot produce a real playable stream.
class ExtractionException implements Exception {
  final String message;
  ExtractionException(this.message);
  @override
  String toString() => 'ExtractionException: $message';
}

/// Real data source for YouTube Music + SoundCloud.
///
/// YouTube: discovers live Invidious API instances from api.invidious.io and
/// resolves audio-only AAC formats (no YouTube player, no ads).
/// SoundCloud: auto-detects the current public client_id and uses api-v2.
/// Everything is a live network call. No mock data, no fake URLs.
class ExtractorService {
  ExtractorService({this.quality = AudioQuality.auto});

  AudioQuality quality;

  /// Optional manual SoundCloud client_id override. Auto-detection is used
  /// when this is blank.
  String soundCloudClientId = '';

  static const Duration _cacheTtl = Duration(hours: 1);

  static const List<String> _fallbackInvidiousInstances = [
    'https://yt.chocolatemoo53.com',
    'https://inv.nadeko.net',
    'https://invidious.nerdvpn.de',
  ];

  List<String> _invidiousInstances =
      List<String>.from(_fallbackInvidiousInstances);
  DateTime? _invidiousFetchedAt;

  String? _discoveredSoundCloudClientId;
  DateTime? _soundCloudClientIdFetchedAt;

  //--------------------------------------------------------------------------
  // Instance/client discovery
  //--------------------------------------------------------------------------

  Future<List<String>> _invidiousInstancesNow() async {
    final now = DateTime.now();
    if (_invidiousFetchedAt != null &&
        now.difference(_invidiousFetchedAt!) < _cacheTtl &&
        _invidiousInstances.isNotEmpty) {
      return _invidiousInstances;
    }

    try {
      final response = await http
          .get(
            Uri.parse(
              'https://api.invidious.io/instances.json?sort_by=health',
            ),
            headers: _youtubeHeaders(),
          )
          .timeout(const Duration(seconds: 12));

      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body) as List<dynamic>;
        final live = <String>[];

        for (final entry in decoded) {
          if (entry is! List || entry.length < 2) continue;
          final info = entry[1];
          if (info is! Map) continue;

          final uri = info['uri']?.toString() ?? '';
          final hasApi = info['api'] == true;
          final isHttps = (info['type']?.toString() ?? '') == 'https';
          final monitor = info['monitor'];
          final isDown = monitor is Map && monitor['down'] == true;

          if (hasApi && isHttps && uri.isNotEmpty && !isDown) {
            live.add(uri);
          }
        }

        if (live.isNotEmpty) {
          _invidiousInstances = live;
          _invidiousFetchedAt = now;
          return live;
        }
      }
    } catch (e) {
      debugPrint('[ExtractorService] Invidious discovery failed: $e');
    }

    // Last known good fallback (verified live from this environment).
    return _fallbackInvidiousInstances;
  }

  Future<T> _tryInvidious<T>(Future<T> Function(String base) fn) async {
    final instances = List<String>.from(await _invidiousInstancesNow())
      ..shuffle();
    Exception? lastError;

    for (final base in instances) {
      try {
        return await fn(base);
      } catch (e) {
        lastError = e is Exception ? e : Exception(e.toString());
        debugPrint('[ExtractorService] Invidious $base failed: $e');
      }
    }

    throw lastError ??
        ExtractionException('No working YouTube instance is available.');
  }

  Future<String> _soundCloudClientId() async {
    final manual = soundCloudClientId.trim();
    if (manual.isNotEmpty) return manual;

    final now = DateTime.now();
    if (_discoveredSoundCloudClientId != null &&
        _soundCloudClientIdFetchedAt != null &&
        now.difference(_soundCloudClientIdFetchedAt!) < _cacheTtl) {
      return _discoveredSoundCloudClientId!;
    }

    try {
      final home = await http
          .get(Uri.parse('https://soundcloud.com/'), headers: _soundCloudHeaders())
          .timeout(const Duration(seconds: 15));

      if (home.statusCode == 200) {
        final assets = RegExp(r'https://a-v2\.sndcdn\.com/assets/[A-Za-z0-9._-]+\.js')
            .allMatches(home.body)
            .map((m) => m.group(0)!)
            .toList();

        // Scan the first few bundles in parallel. Sequential scanning could
        // take 12 * 15s before the first playable request was even made.
        final found = await Future.wait(
          assets.take(12).map((asset) async {
            try {
              final js = await http
                  .get(Uri.parse(asset), headers: _soundCloudHeaders())
                  .timeout(const Duration(seconds: 10));
              if (js.statusCode != 200) return null;
              final match = RegExp(
                r"client_id.{0,12}?([A-Za-z0-9]{32})",
              ).firstMatch(js.body);
              return match?.group(1);
            } catch (e) {
              debugPrint('[ExtractorService] SoundCloud asset scan failed: $e');
              return null;
            }
          }),
        );

        for (final id in found) {
          if (id == null || id.isEmpty) continue;
          _discoveredSoundCloudClientId = id;
          _soundCloudClientIdFetchedAt = now;
          return id;
        }
      }
    } catch (e) {
      debugPrint('[ExtractorService] SoundCloud client_id discovery failed: $e');
    }

    throw ExtractionException(
      'Could not auto-detect a SoundCloud client_id. '
      'Paste a current one in Settings → SoundCloud Client ID.',
    );
  }

  void _invalidateSoundCloudClientId() {
    if (soundCloudClientId.trim().isEmpty) {
      _discoveredSoundCloudClientId = null;
      _soundCloudClientIdFetchedAt = null;
    }
  }

  Future<http.Response> _soundCloudGet(
    Uri uri, {
    bool allowRetry = true,
  }) async {
    final clientId = await _soundCloudClientId();
    final withClientId = uri.replace(
      queryParameters: <String, dynamic>{
        ...uri.queryParameters,
        'client_id': clientId,
      },
    );

    final response = await http
        .get(withClientId, headers: _soundCloudHeaders())
        .timeout(const Duration(seconds: 20));

    if ((response.statusCode == 401 || response.statusCode == 403) &&
        allowRetry &&
        soundCloudClientId.trim().isEmpty) {
      _invalidateSoundCloudClientId();
      return _soundCloudGet(uri, allowRetry: false);
    }

    return response;
  }

  //--------------------------------------------------------------------------
  // CANONICAL API
  //--------------------------------------------------------------------------

  Future<List<Track>> search(String query, {String source = 'all'}) async {
    if (query.trim().isEmpty) return [];

    final futures = <Future<List<Track>>>[];
    final errors = <String>[];

    if (source == 'youtube' || source == 'all') {
      futures.add(
        _searchYouTube(query).catchError((Object e) {
          errors.add('YouTube: $e');
          return <Track>[];
        }),
      );
    }
    if (source == 'soundcloud' || source == 'all') {
      futures.add(
        _searchSoundCloud(query).catchError((Object e) {
          errors.add('SoundCloud: $e');
          return <Track>[];
        }),
      );
    }

    final results = await Future.wait(futures);
    final all = <Track>[];
    for (final list in results) {
      all.addAll(list);
    }

    if (all.isEmpty && errors.isNotEmpty) {
      throw ExtractionException(errors.join(' | '));
    }

    return _dedupe(all);
  }

  Future<String> getStreamUrl(Track track) async {
    try {
      if (track.source == 'soundcloud') {
        return await _resolveSoundCloudStream(track);
      }
      return await _resolveYouTubeStream(track);
    } on ExtractionException {
      rethrow;
    } catch (e, st) {
      debugPrint('[ExtractorService] getStreamUrl error: $e\n$st');
      throw ExtractionException('Failed to resolve stream for ${track.title}: $e');
    }
  }

  Future<List<Track>> getRelated(Track track, {int limit = 10}) async {
    final results = await search('${track.title} ${track.artist}',
            source: track.source == 'soundcloud' ? 'soundcloud' : 'youtube')
      ..removeWhere((t) => t.id == track.id);
    return results.take(limit).toList();
  }

  Future<List<Track>> searchAll(String query) => search(query, source: 'all');

  Future<List<Track>> searchYouTubeMusic(String query) =>
      search(query, source: 'youtube');

  Future<List<Track>> searchSoundCloud(String query) =>
      search(query, source: 'soundcloud');

  Future<String> resolveStreamUrl(Track track) => getStreamUrl(track);

  Future<List<Track>> getRelatedItems(Track track, {int limit = 10}) =>
      getRelated(track, limit: limit);

  Future<List<Track>> getSameArtist(Track track, {int limit = 10}) async {
    final results = await search(track.artist, source: track.source)
      ..removeWhere((t) => t.id == track.id);
    return results.take(limit).toList();
  }

  /// Downloads the resolved audio once. `http.get` follows SoundCloud's CDN
  /// redirect automatically, unlike a raw `Request.send()`.
  Future<Uint8List> downloadStreamBytes(
    String streamUrl, {
    String source = 'youtube',
  }) async {
    final response = await http
        .get(
          Uri.parse(streamUrl),
          headers: source == 'soundcloud'
              ? _soundCloudHeaders()
              : _youtubeHeaders(),
        )
        .timeout(const Duration(seconds: 90));

    if (response.statusCode != 200 && response.statusCode != 206) {
      throw ExtractionException(
        'Stream download failed (HTTP ${response.statusCode})',
      );
    }
    return response.bodyBytes;
  }

  //--------------------------------------------------------------------------
  // YouTube via live Invidious instances — audio-only, no ads
  //--------------------------------------------------------------------------

  Future<List<Track>> _searchYouTube(String query) async {
    return _tryInvidious((base) async {
      final uri = Uri.parse(
        '$base/api/v1/search?q=${Uri.encodeComponent(query)}&type=video',
      );
      final response = await http
          .get(uri, headers: _youtubeHeaders())
          .timeout(const Duration(seconds: 15));

      if (response.statusCode != 200) {
        throw ExtractionException(
          'YouTube search failed (HTTP ${response.statusCode})',
        );
      }

      final decoded = jsonDecode(response.body);
      final items = decoded is List<dynamic> ? decoded : const <dynamic>[];

      return items.map((item) {
        final id = (item['videoId'] ?? '').toString();
        return Track(
          id: id,
          source: 'youtube',
          title: (item['title'] ?? 'Unknown Title').toString(),
          artist: (item['authorName'] ?? 'Unknown Artist').toString(),
          artworkUrl: 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
          streamUrl: 'https://www.youtube.com/watch?v=$id',
          duration: Duration(seconds: _asInt(item['lengthSeconds'])),
        );
      }).toList();
    });
  }

  Future<String> _resolveYouTubeStream(Track track) async {
    return _tryInvidious((base) async {
      final uri = Uri.parse('$base/api/v1/videos/${track.id}');
      final response = await http
          .get(uri, headers: _youtubeHeaders())
          .timeout(const Duration(seconds: 15));

      if (response.statusCode != 200) {
        throw ExtractionException(
          'YouTube stream resolve failed (HTTP ${response.statusCode})',
        );
      }

      final json = jsonDecode(response.body) as Map<String, dynamic>;
      final adaptiveFormats =
          json['adaptiveFormats'] as List<dynamic>? ?? const <dynamic>[];

      final candidates = <AudioFormat>[];
      for (final format in adaptiveFormats) {
        if (format is! Map) continue;
        // Invidious instances use either "type" or "mimeType" for this field.
        final mime =
            (format['mimeType'] ?? format['type'] ?? '').toString();
        if (!mime.toLowerCase().startsWith('audio/')) continue;

        final url = (format['url'] ?? '').toString();
        if (url.isEmpty) continue;

        candidates.add(
          AudioFormat(
            bitrate: _asInt(format['bitrate']),
            url: url,
            mimeType: mime,
          ),
        );
      }

      if (candidates.isEmpty) {
        throw ExtractionException(
          'No audio-only stream available for "${track.title}".',
        );
      }

      // iOS/AVPlayer plays AAC/m4a reliably. Prefer it over Opus/WebM.
      final aac = candidates.where((f) => _isAac(f.mimeType)).toList();
      final pool = aac.isNotEmpty ? aac : candidates;
      pool.sort((a, b) => quality == AudioQuality.dataSaver
          ? a.bitrate.compareTo(b.bitrate)
          : b.bitrate.compareTo(a.bitrate));

      final best = pool.first;
      debugPrint(
        '[ExtractorService] YouTube audio: ${track.title} → '
        '${best.mimeType} @ ${best.bitrate}bps',
      );
      return best.url;
    });
  }

  /// Resolves a YouTube video stream for the WATCH side.
  ///
  /// Prefers a progressive MP4 (audio + video) when an instance provides one.
  /// Otherwise returns an adaptive MP4 video stream and the caller plays the
  /// matching AAC audio stream separately, in sync.
  Future<VideoStream> resolveVideoStreamUrl(Track track) async {
    if (track.source != 'youtube') {
      throw ExtractionException('Only YouTube results can be watched.');
    }

    return _tryInvidious((base) async {
      final response = await http
          .get(
            Uri.parse('$base/api/v1/videos/${track.id}'),
            headers: _youtubeHeaders(),
          )
          .timeout(const Duration(seconds: 15));

      if (response.statusCode != 200) {
        throw ExtractionException(
          'YouTube video resolve failed (HTTP ${response.statusCode})',
        );
      }

      final json = jsonDecode(response.body) as Map<String, dynamic>;
      final progressive =
          json['formatStreams'] as List<dynamic>? ?? const <dynamic>[];
      final adaptive =
          json['adaptiveFormats'] as List<dynamic>? ?? const <dynamic>[];

      final withAudio = <VideoFormat>[];
      for (final format in progressive) {
        if (format is! Map) continue;
        final mime = (format['type'] ?? format['mimeType'] ?? '').toString();
        final url = (format['url'] ?? '').toString();
        if (!mime.toLowerCase().startsWith('video/mp4') || url.isEmpty) {
          continue;
        }
        withAudio.add(
          VideoFormat(
            bitrate: _asInt(format['bitrate']),
            url: url,
            mimeType: mime,
          ),
        );
      }
      if (withAudio.isNotEmpty) {
        withAudio.sort((a, b) => quality == AudioQuality.dataSaver
            ? a.bitrate.compareTo(b.bitrate)
            : b.bitrate.compareTo(a.bitrate));
        return VideoStream(withAudio.first.url, hasAudio: true);
      }

      final videoOnly = <VideoFormat>[];
      for (final format in adaptive) {
        if (format is! Map) continue;
        final mime = (format['mimeType'] ?? format['type'] ?? '').toString();
        final url = (format['url'] ?? '').toString();
        if (!mime.toLowerCase().startsWith('video/mp4') || url.isEmpty) {
          continue;
        }
        videoOnly.add(
          VideoFormat(
            bitrate: _asInt(format['bitrate']),
            url: url,
            mimeType: mime,
          ),
        );
      }
      if (videoOnly.isEmpty) {
        throw ExtractionException(
          'No MP4 video stream available for "${track.title}".',
        );
      }
      videoOnly.sort((a, b) => quality == AudioQuality.dataSaver
          ? a.bitrate.compareTo(b.bitrate)
          : b.bitrate.compareTo(a.bitrate));
      return VideoStream(videoOnly.first.url, hasAudio: false);
    });
  }

  /// Audio side filter: SoundCloud tracks are always songs. YouTube results
  /// must look like a song/official audio, not a clip, vlog or tutorial.
  bool isSongTrack(Track track) {
    if (track.source == 'soundcloud') return true;

    final title = track.title.toLowerCase();
    final artist = track.artist.toLowerCase();
    const notSongs = [
      'trailer', 'teaser', 'tutorial', 'podcast', 'interview',
      'reaction', 'review', 'shorts', 'vlog', 'commentary',
      'behind the scenes', 'making of',
    ];
    if (notSongs.any(title.contains)) return false;

    const songHints = [
      'official audio', 'official video', 'official music video',
      'audio', 'lyrics', 'lyric', 'vevo', 'music', 'visualizer',
      'full song', 'single',
    ];
    if (songHints.any((k) => title.contains(k) || artist.contains(k))) {
      return true;
    }

    final duration = track.duration;
    return duration >= const Duration(seconds: 45) &&
        duration <= const Duration(minutes: 15);
  }

  //--------------------------------------------------------------------------
  // SoundCloud via api-v2 — live public JSON, no player, no ads
  //--------------------------------------------------------------------------

  Future<List<Track>> _searchSoundCloud(String query) async {
    final uri = Uri.parse(
      'https://api-v2.soundcloud.com/search/tracks'
      '?q=${Uri.encodeComponent(query)}&limit=20',
    );
    final response = await _soundCloudGet(uri);

    if (response.statusCode != 200) {
      throw ExtractionException(
        'SoundCloud search failed (HTTP ${response.statusCode}).',
      );
    }

    final decoded = jsonDecode(response.body);
    final items = decoded is Map
        ? (decoded['collection'] as List<dynamic>? ?? const <dynamic>[])
        : (decoded is List<dynamic> ? decoded : const <dynamic>[]);

    return items.map((item) {
      if (item is! Map) {
        return Track(
          id: '',
          source: 'soundcloud',
          title: 'Unknown Title',
          artist: 'Unknown Artist',
          streamUrl: '',
          duration: Duration.zero,
        );
      }

      final user = item['user'] is Map ? item['user'] as Map : const <dynamic, dynamic>{};
      final artwork = item['artwork_url']?.toString();
      final artworkUrl = (artwork != null && artwork.isNotEmpty)
          ? artwork.replaceFirst('-large', '-t500x500')
          : null;

      return Track(
        id: (item['id'] ?? '').toString(),
        source: 'soundcloud',
        title: (item['title'] ?? 'Unknown Title').toString(),
        artist: (user['username'] ?? 'Unknown Artist').toString(),
        artworkUrl: artworkUrl,
        streamUrl: (item['permalink_url'] ?? '').toString(),
        duration: Duration(milliseconds: _asInt(item['duration'])),
      );
    }).toList();
  }

  Future<String> _resolveSoundCloudStream(Track track) async {
    final trackResponse = await _soundCloudGet(
      Uri.parse('https://api-v2.soundcloud.com/tracks/${track.id}'),
    );

    if (trackResponse.statusCode != 200) {
      throw ExtractionException(
        'SoundCloud track resolve failed (HTTP ${trackResponse.statusCode}).',
      );
    }

    final json = jsonDecode(trackResponse.body) as Map<String, dynamic>;
    final media = json['media'];
    final transcodings =
        (media is Map ? media['transcodings'] : null) as List<dynamic>? ??
            const <dynamic>[];

    if (transcodings.isEmpty) {
      throw ExtractionException(
        'No streamable audio found for "${track.title}".',
      );
    }

    Map? progressive;
    Map? fallback;
    for (final item in transcodings) {
      if (item is! Map) continue;
      fallback ??= item;
      final format = item['format'];
      if (format is Map && (format['protocol'] ?? '').toString() == 'progressive') {
        progressive = item;
        break;
      }
    }

    final chosen = progressive ?? fallback;
    if (chosen == null) {
      throw ExtractionException(
        'No playable SoundCloud format for "${track.title}".',
      );
    }

    final mediaUrl = (chosen['url'] ?? '').toString();
    if (mediaUrl.isEmpty) {
      throw ExtractionException('SoundCloud returned an empty media URL.');
    }

    final mediaResponse = await _soundCloudGet(Uri.parse(mediaUrl));
    if (mediaResponse.statusCode != 200) {
      throw ExtractionException(
        'SoundCloud media resolve failed (HTTP ${mediaResponse.statusCode}).',
      );
    }

    final mediaJson = jsonDecode(mediaResponse.body) as Map<String, dynamic>;
    final cdnUrl = (mediaJson['url'] ?? '').toString();
    if (cdnUrl.isEmpty) {
      throw ExtractionException('SoundCloud returned no CDN stream URL.');
    }

    debugPrint('[ExtractorService] SoundCloud audio: ${track.title}');
    return cdnUrl;
  }

  //--------------------------------------------------------------------------
  // Helpers
  //--------------------------------------------------------------------------

  List<Track> _dedupe(List<Track> tracks) {
    final seen = <String>{};
    final out = <Track>[];
    for (final track in tracks) {
      final key = '${track.source}|${track.id}';
      if (seen.add(key)) out.add(track);
    }
    return out;
  }

  bool _isAac(String mimeType) {
    final mime = mimeType.toLowerCase();
    return mime.contains('audio/mp4') ||
        mime.contains('audio/aac') ||
        mime.contains('audio/m4a') ||
        mime.contains('mp4a');
  }

  int _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? 0;
    return 0;
  }

  Map<String, String> _youtubeHeaders() => {
        'User-Agent':
            'Mozilla/5.0 (iPhone; CPU iPhone OS 15_0 like Mac OS X) '
                'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.0 '
                'Mobile/15E148 Safari/604.1',
        'Accept': '*/*',
        'Accept-Language': 'en-US,en;q=0.9',
        'Referer': 'https://www.youtube.com/',
      };

  Map<String, String> _soundCloudHeaders() => {
        // SoundCloud serves an empty 202 to mobile Safari UAs; desktop UA is
        // required for client_id discovery.
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
                'AppleWebKit/537.36 (KHTML, like Gecko) '
                'Chrome/126.0.0.0 Safari/537.36',
        'Accept': 'application/json, text/plain, */*',
        'Accept-Language': 'en-US,en;q=0.9',
        'Referer': 'https://soundcloud.com/',
        'Origin': 'https://soundcloud.com',
      };

  /// Headers just_audio should use when streaming a resolved URL directly.
  Map<String, String> streamHeaders(String source) =>
      source == 'soundcloud' ? _soundCloudHeaders() : _youtubeHeaders();

  void dispose() {}
}

class AudioFormat {
  final int bitrate;
  final String url;
  final String mimeType;

  AudioFormat({
    required this.bitrate,
    required this.url,
    required this.mimeType,
  });
}

class VideoFormat {
  final int bitrate;
  final String url;
  final String mimeType;

  VideoFormat({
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
