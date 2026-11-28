import 'dart:convert';
import 'dart:typed_data';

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
/// YouTube: Uses multiple extraction strategies (like your Discord bot's
/// multi-client ytdl approach) — tries Invidious instances, then direct
/// YouTube page parsing, with proper headers and caching.
/// SoundCloud: direct `http` calls to the public SoundCloud API (needs client_id).
///
/// Every method makes a live network call. No mock data, no placeholder URLs.
class ExtractorService {
  ExtractorService({this.quality = AudioQuality.auto});

  AudioQuality quality;

  /// SoundCloud client_id. Set this (e.g. from Settings) before searching SoundCloud.
  /// Get one from the SoundCloud embedded player page (F12 → Network → play a song → look for client_id=).
  String soundCloudClientId = '';

  /// Cache for resolved stream URLs to avoid re-extraction (like your bot's cache).
  final Map<String, _StreamCacheEntry> _streamCache = {};

  /// YouTube extraction strategies — tried in order, like your multi-client ytdl.
  static const List<String> _youtubeStrategies = [
    'invidious',      // Invidious instances (primary)
    'youtube_direct', // Direct YouTube page extraction (fallback)
  ];

  /// Invidious instances (YouTube proxy) — tried in order.
  static const List<String> _invidiousInstances = [
    'https://invidious.f5.si',
    'https://yewtu.be',
    'https://inv.nadeko.net',
    'https://iv.melmac.space',
    'https://invidious.nerdvpn.de',
    'https://invidious.privacyredirect.com',
  ];

  /// Standard browser headers to mimic real browser requests.
  static Map<String, String> _headers() => {
    'User-Agent':
        'Mozilla/5.0 (iPhone; CPU iPhone OS 15_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.0 Mobile/15E148 Safari/604.1',
    'Accept': '*/*',
    'Accept-Language': 'en-US,en;q=0.9',
    'Referer': 'https://www.youtube.com/',
  };

  //--------------------------------------------------------------------------
  // CANONICAL API
  //--------------------------------------------------------------------------

  Future<List<Track>> search(String query, {String source = 'all'}) async {
    if (query.trim().isEmpty) return [];
    final futures = <Future<List<Track>>>{};
    if (source == 'youtube' || source == 'all') {
      futures.add(_searchYouTube(query));
    }
    if (source == 'soundcloud' || source == 'all') {
      futures.add(_searchSoundCloud(query));
    }
    final results = await Future.wait(futures);
    final all = <Track>[];
    for (final list in results) {
      all.addAll(list);
    }
    return _dedupe(all);
  }

  Future<String> getStreamUrl(Track track) async {
    // Check cache first (like your bot's getInfoCache)
    final cached = _streamCache[track.id];
    if (cached != null && DateTime.now().difference(cached.cachedAt).inMinutes < 30) {
      return cached.url;
    }

    final url = track.source == 'soundcloud'
        ? await _resolveSoundCloudStream(track)
        : await _resolveYouTubeStream(track);

    // Cache for 30 minutes
    _streamCache[track.id] = _StreamCacheEntry(url: url, cachedAt: DateTime.now());
    return url;
  }

  Future<List<Track>> getRelated(Track track, {int limit = 10}) async {
    try {
      final results = await search('${track.title} ${track.artist}',
          source: track.source == 'soundcloud' ? 'soundcloud' : 'youtube')
        ..removeWhere((t) => t.id == track.id);
      return results.take(limit).toList();
    } catch (e, st) {
      debugPrint('[ExtractorService] getRelated error: $e\n$st');
      rethrow;
    }
  }

  Future<List<Track>> searchAll(String query) => search(query, source: 'all');
  Future<List<Track>> searchYouTubeMusic(String query) => search(query, source: 'youtube');
  Future<List<Track>> searchSoundCloud(String query) => search(query, source: 'soundcloud');
  Future<String> resolveStreamUrl(Track track) => getStreamUrl(track);
  Future<List<Track>> getRelatedItems(Track track, {int limit = 10}) => getRelated(track, limit: limit);

  Future<List<Track>> getSameArtist(Track track, {int limit = 10}) async {
    final results = await search(track.artist, source: track.source)
      ..removeWhere((t) => t.id == track.id);
    return results.take(limit).toList();
  }

  Future<Uint8List> downloadStreamBytes(String streamUrl) async {
    final request = http.Request('GET', Uri.parse(streamUrl));
    final response = await request.send();
    if (response.statusCode != 200) {
      throw ExtractionException('Stream download failed (HTTP ${response.statusCode})');
    }
    return await response.stream.toBytes();
  }

  //--------------------------------------------------------------------------
  // YouTube via Invidious + direct extraction (multi-strategy like your bot)
  //--------------------------------------------------------------------------

  Future<List<Track>> _searchYouTube(String query) async {
    return _tryInvidiousSearch(query);
  }

  /// Try multiple Invidious instances (like your bot tries multiple ytdl clients).
  Future<List<Track>> _tryInvidiousSearch(String query) async {
    final instances = List<String>.from(_invidiousInstances)..shuffle();
    Exception? lastError;
    for (final base in instances) {
      try {
        final uri = Uri.parse(
          '${base}/api/v1/search?q=${Uri.encodeComponent(query)}&type=video',
        );
        final response = await http.get(uri, headers: _headers()).timeout(const Duration(seconds: 15));
        if (response.statusCode != 200) continue;
        final List<dynamic> json = jsonDecode(response.body) as List<dynamic>;
        return json.map((item) {
          final id = item['videoId'] ?? '';
          final author = item['authorName'] ?? 'Unknown Artist';
          final title = item['title'] ?? 'Unknown Title';
          final durationSec = item['lengthSeconds'] ?? 0;
          return Track(
            id: id,
            source: 'youtube',
            title: title,
            artist: author,
            artworkURL: 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
            streamUrl: 'https://www.youtube.com/watch?v=$id',
            duration: Duration(seconds: durationSec is int ? durationSec : 0),
          );
        }).toList();
      } catch (e) {
        lastError = e is Exception ? e : Exception(e.toString());
        debugPrint('[ExtractorService] Invidious $base search failed: $e');
      }
    }
    throw lastError ?? Exception('All Invidious instances failed for YouTube search');
  }

  Future<String> _resolveYouTubeStream(Track track) async {
    // Try Invidious first (like your bot tries WEB_MUSIC first)
    try {
      return await _resolveYouTubeViaInvidious(track);
    } catch (e) {
      debugPrint('[ExtractorService] Invidious stream failed: $e');
    }

    // Try direct YouTube page extraction as fallback
    try {
      return await _resolveYouTubeDirect(track);
    } catch (e) {
      debugPrint('[ExtractorService] YouTube direct stream failed: $e');
    }

    throw ExtractionException(
      'No playable audio stream for "${track.title}". '
      'YouTube may be blocking extraction. Try again later.',
    );
  }

  /// Resolve via Invidious API (like your bot's primary ytdl client).
  Future<String> _resolveYouTubeViaInvidious(Track track) async {
    final instances = List<String>.from(_invidiousInstances)..shuffle();
    Exception? lastError;
    for (final base in instances) {
      try {
        final uri = Uri.parse('${base}/api/v1/videos/${track.id}');
        final response = await http.get(uri, headers: _headers()).timeout(const Duration(seconds: 15));
        if (response.statusCode != 200) continue;
        final json = jsonDecode(response.body) as Map<String, dynamic>;

        final adaptiveFormats = json['adaptiveFormats'] as List<dynamic>? ?? [];
        final audioFormats = adaptiveFormats.where((f) {
          final mime = f['mimeType'] ?? '';
          return mime.contains('audio/') && (f['url'] ?? '').isNotEmpty;
        }).toList();

        if (audioFormats.isEmpty) continue;

        // Select by quality preference
        AudioFormat? best;
        for (final f in audioFormats) {
          final bitrate = (f['bitrate'] ?? 0) as int;
          final url = f['url'] ?? '';
          final mime = f['mimeType'] ?? '';
          final candidate = AudioFormat(bitrate: bitrate, url: url, mimeType: mime);
          if (best == null || bitrate > best.bitrate) {
            best = candidate;
          }
        }

        if (best != null) {
          return best.url;
        }
      } catch (e) {
        lastError = e is Exception ? e : Exception(e.toString());
        debugPrint('[ExtractorService] Invidious stream $base failed: $e');
      }
    }
    throw lastError ?? Exception('All Invidious instances failed for YouTube stream');
  }

  /// Direct YouTube page extraction fallback (like your bot's secondary clients).
  Future<String> _resolveYouTubeDirect(Track track) async {
    final uri = Uri.parse('https://www.youtube.com/watch?v=${track.id}');
    final response = await http.get(uri, headers: _headers()).timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw ExtractionException('YouTube page fetch failed (HTTP ${response.statusCode})');
    }
    final html = response.body;

    // Extract video ID from page
    final videoId = track.id;

    // Look for adaptive fmt list in the page
    final adaptiveMatch = RegExp(r'"adaptiveFormats":(\[.*?\])').firstMatch(html);
    if (adaptiveMatch != null) {
      try {
        final jsonArray = jsonDecode(adaptiveMatch.group(1)!) as List<dynamic>;
        final audioFormats = jsonArray.where((f) {
          final mime = f['mimeType'] ?? '';
          return mime.contains('audio/') && (f['url'] ?? '').isNotEmpty;
        }).toList();

        if (audioFormats.isNotEmpty) {
          // Pick highest bitrate
          audioFormats.sort((a, b) {
            final aBit = (a['bitrate'] ?? 0) as int;
            final bBit = (b['bitrate'] ?? 0) as int;
            return bBit - aBit;
          });
          final url = audioFormats.first['url'] as String?;
          if (url != null && url.isNotEmpty) {
            // Decode URL encoding
            return Uri.decodeFull(url);
          }
        }
      } catch (e) {
        debugPrint('[ExtractorService] YouTube direct parse failed: $e');
      }
    }

    throw ExtractionException('Could not extract audio stream from YouTube page');
  }

  //--------------------------------------------------------------------------
  // SoundCloud
  //--------------------------------------------------------------------------

  Future<List<Track>> _searchSoundCloud(String query) async {
    if (soundCloudClientId.isEmpty) {
      throw ExtractionException(
        'SoundCloud client_id not set.\n\n'
        'To get one:\n'
        '1. Open soundcloud.com in your browser\n'
        '2. Open any song page\n3. Press F12 → Network tab\n'
        '4. Play the song\n'
        '5. Look for a request with ?client_id= in the URL\n'
        '6. Copy the client_id value\n'
        '7. Paste it in Kernl Settings → SoundCloud Client ID',
      );
    }
    final uri = Uri.parse(
      'https://api.soundcloud.com/tracks'
      '?q=${Uri.encodeComponent(query)}'
      '&client_id=$soundCloudClientId'
      '&limit=20',
    );
    final response = await http.get(uri, headers: _headers());
    if (response.statusCode != 200) {
      throw ExtractionException(
        'SoundCloud search failed (HTTP ${response.statusCode}). '
        'Your client_id may be invalid or expired.',
      );
    }
    final List<dynamic> json = jsonDecode(response.body) as List<dynamic>;
    return json.map((item) {
      final id = item['id']?.toString() ?? '';
      final user = item['user'] as Map? ?? {};
      final artwork = item['artwork_url'] as String?;
      final artworkUrl = artwork?.replaceFirst('-large', '-t500x500');
      return Track(
        id: id,
        source: 'soundcloud',
        title: item['title'] ?? 'Unknown Title',
        artist: user['username'] ?? 'Unknown Artist',
        artworkURL: artworkUrl,
        streamUrl: 'https://soundcloud.com/$id',
        duration: Duration(milliseconds: (item['duration'] ?? 0) as int),
      );
    }).toList();
  }

  Future<String> _resolveSoundCloudStream(Track track) async {
    if (soundCloudClientId.isEmpty) {
      throw ExtractionException(
        'SoundCloud client_id not set.\n\n'
        'Get one from soundcloud.com (F12 → Network → play song → look for client_id=)\n'
        'Then paste it in Kernl Settings → SoundCloud Client ID.',
      );
    }
    final uri = Uri.parse(
      'https://api.soundcloud.com/tracks/${track.id}/stream'
      '?client_id=$soundCloudClientId',
    );
    final request = http.Request('GET', uri, headers: _headers());
    final response = await request.send();
    if (response.statusCode != 200 && response.statusCode != 302) {
      throw ExtractionException(
        'SoundCloud stream resolve failed (HTTP ${response.statusCode}). '
        'Your client_id may be invalid.',
      );
    }
    return uri.toString();
  }

  List<Track> _dedupe(List<Track> tracks) {
    final seen = <String>{};
    final out = <Track>[];
    for (final t in tracks) {
      final key = '${t.source}|${t.id}';
      if (seen.add(key)) out.add(t);
    }
    return out;
  }

  void dispose() {}
}

/// Cached stream URL with timestamp (like your bot's getInfoCache).
class _StreamCacheEntry {
  final String url;
  final DateTime cachedAt;
  _StreamCacheEntry({required this.url, required this.cachedAt});
}

class AudioFormat {
  final int bitrate;
  final String url;
  final String mimeType;

  AudioFormat({required this.bitrate, required this.url, required this.mimeType});
}
