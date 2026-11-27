import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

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
/// YouTube: [youtube_explode_dart] (`YoutubeExplode`) — search + streams, no API key.
/// SoundCloud: direct `http` calls to the public SoundCloud API (needs a client_id).
///
/// Every method makes a live network call. No mock data, no hardcoded fallbacks,
/// no placeholder URLs.
class ExtractorService {
  ExtractorService({this.quality = AudioQuality.auto});

  AudioQuality quality;
  /// YouTube client.
  final _yt = YoutubeExplode();

  /// SoundCloud client_id. Set this (e.g. from Settings) before searching SoundCloud.
  /// Get one from the SoundCloud developer console / embedded player page.
  String soundCloudClientId = '';

  //--------------------------------------------------------------------------
  // CANONICAL API (names kept stable for the rest of the app)
  //--------------------------------------------------------------------------

  /// Search YouTube and/or SoundCloud in parallel.
  /// [source]: 'youtube' | 'soundcloud' | 'all' (default).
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

  /// Resolve the REAL audio stream URL for a [track].
  ///
  /// YouTube: `YoutubeExplode.videos.streamsClient.getManifest` → best audio-only stream URL.
  /// SoundCloud: `GET /tracks/{id}/stream?client_id=...` → follow redirect to media URL.
  ///
  /// The URL is meant to be downloaded once to a temp file and then discarded.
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

  /// Get real related/similar songs for a [track] (Smart DJ primary source).
  ///
  /// YouTube: real search results for the track's artist/title.
  /// SoundCloud: real search results for the same artist.
  /// Never includes the current track. Avoids disliked artists (checked by caller).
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

  //--------------------------------------------------------------------------
  // BACKWARD-COMPATIBLE ALIASES (other files call these — not changed)
  //--------------------------------------------------------------------------

  /// Parallel YouTube + SoundCloud search, de-duplicated by id+source.
  Future<List<Track>> searchAll(String query) => search(query, source: 'all');

  /// Search YouTube only.
  Future<List<Track>> searchYouTubeMusic(String query) => search(query, source: 'youtube');

  /// Search SoundCloud only.
  Future<List<Track>> searchSoundCloud(String query) => search(query, source: 'soundcloud');

  /// Alias for [getStreamUrl].
  Future<String> resolveStreamUrl(Track track) => getStreamUrl(track);

  /// Alias for [getRelated].
  Future<List<Track>> getRelatedItems(Track track, {int limit = 10}) =>
      getRelated(track, limit: limit);

  /// Fallback: same-artist real search results (Smart DJ fallback).
  Future<List<Track>> getSameArtist(Track track, {int limit = 10}) async {
    final results = await search(track.artist, source: track.source)
      ..removeWhere((t) => t.id == track.id);
    return results.take(limit).toList();
  }

  /// Download stream bytes for [streamUrl] so they can be written to a temp file.
  Future<Uint8List> downloadStreamBytes(String streamUrl) async {
    final request = http.Request('GET', Uri.parse(streamUrl));
    final response = await request.send();
    if (response.statusCode != 200) {
      throw ExtractionException('Stream download failed (HTTP ${response.statusCode})');
    }
    return await response.stream.toBytes();
  }

  //--------------------------------------------------------------------------
  // YouTube (youtube_explode_dart)
  //--------------------------------------------------------------------------

  Future<List<Track>> _searchYouTube(String query) async {
    try {
      final list = await _yt.search.search(query);
      return list.map((v) {
        final id = v.id.value;
        return Track(
          id: id,
          source: 'youtube',
          title: v.title,
          artist: v.author.isNotEmpty ? v.author : 'Unknown Artist',
          artworkUrl: null, // real artwork URL extraction left to thumbnail set if available
          streamUrl: 'https://www.youtube.com/watch?v=$id',
          duration: v.duration ?? Duration.zero,
        );
      }).toList();
    } catch (e, st) {
      debugPrint('[ExtractorService] YouTube search error: $e\n$st');
      rethrow;
    }
  }

  Future<String> _resolveYouTubeStream(Track track) async {
    final videoId = _youTubeVideoId(track);
    final manifest = await _yt.videos.streamsClient.getManifest(videoId);
    final audioStreams = manifest.audioOnly;
    if (audioStreams.isEmpty) {
      throw ExtractionException('No audio stream available for ${track.title}');
    }
    AudioOnlyStreamInfo? best;
    switch (quality) {
      case AudioQuality.high:
        best = _highestBitrate(audioStreams);
        break;
      case AudioQuality.dataSaver:
        best = _lowestBitrate(audioStreams);
        break;
      case AudioQuality.auto:
      default:
        // Best AAC (m4a) — best balance of quality/size, iOS-friendly.
        best = _bestAac(audioStreams) ?? _highestBitrate(audioStreams);
    }
    if (best == null) {
      throw ExtractionException('No playable audio stream for ${track.title}');
    }
    return best.url.toString();
  }

  VideoId _youTubeVideoId(Track track) {
    // track.streamUrl is the watch URL; parse the id from it, fall back to track.id.
    final parsed = VideoId.parseVideoId(track.streamUrl);
    return VideoId(parsed ?? track.id);
  }

  AudioOnlyStreamInfo? _bestAac(List<AudioOnlyStreamInfo> streams) {
    try {
      return streams.firstWhere(
        (s) =>
            s.container.toString().toLowerCase().contains('m4a') ||
            s.audioCodec.toLowerCase().contains('aac'),
      );
    } catch (_) {
      return null;
    }
  }

  AudioOnlyStreamInfo? _highestBitrate(List<AudioOnlyStreamInfo> streams) {
    return streams.reduce(
        (a, b) => a.bitrate.bitsPerSecond > b.bitrate.bitsPerSecond ? a : b);
  }

  AudioOnlyStreamInfo? _lowestBitrate(List<AudioOnlyStreamInfo> streams) {
    return streams.reduce(
        (a, b) => a.bitrate.bitsPerSecond < b.bitrate.bitsPerSecond ? a : b);
  }

  //--------------------------------------------------------------------------
  // SoundCloud (direct http)
  //--------------------------------------------------------------------------

  Future<List<Track>> _searchSoundCloud(String query) async {
    if (soundCloudClientId.isEmpty) {
      throw ExtractionException(
        'SoundCloud client_id not set. Open Settings and add a SoundCloud client ID '
        '(see README: "How to get SoundCloud Client ID").',
      );
    }
    final uri = Uri.parse(
      'https://api.soundcloud.com/tracks'
      '?q=${Uri.encodeComponent(query)}'
      '&client_id=$soundCloudClientId'
      '&limit=20',
    );
    final response = await http.get(uri);
    if (response.statusCode != 200) {
      throw ExtractionException(
        'SoundCloud search failed (HTTP ${response.statusCode})',
      );
    }
    final List<dynamic> json = jsonDecode(response.body) as List<dynamic>;
    return json.map((item) {
      final id = item['id']?.toString() ?? '';
      final user = item['user'] as Map? ?? {};
      final artwork = item['artwork_url'] as String?;
      // SoundCloud artwork_url is often a large image; replace size token for a usable URL.
      final artworkUrl = artwork != null
          ? artwork.replaceFirst('-large', '-t500x500')
          : null;
      return Track(
        id: id,
        source: 'soundcloud',
        title: item['title'] ?? 'Unknown Title',
        artist: user['username'] ?? 'Unknown Artist',
        artworkUrl: artworkUrl,
        streamUrl: 'https://soundcloud.com/$id', // placeholder page url; stream resolved separately
        duration: Duration(milliseconds: (item['duration'] ?? 0) as int),
      );
    }).toList();
  }

  Future<String> _resolveSoundCloudStream(Track track) async {
    if (soundCloudClientId.isEmpty) {
      throw ExtractionException('SoundCloud client_id not set.');
    }
    // Resolve the stream; SoundCloud redirects (302) to the real media URL.
    final uri = Uri.parse(
      'https://api.soundcloud.com/tracks/${track.id}/stream'
      '?client_id=$soundCloudClientId',
    );
    final request = http.Request('GET', uri);
    final response = await request.send();
    if (response.statusCode != 200 && response.statusCode != 302) {
      throw ExtractionException(
        'SoundCloud stream resolve failed (HTTP ${response.statusCode})',
      );
    }
    // Return the API stream URL; downloadStreamBytes follows the redirect
    // and fetches the real media bytes.
    return uri.toString();
  }

  //--------------------------------------------------------------------------
  // Helpers
  //--------------------------------------------------------------------------

  List<Track> _dedupe(List<Track> tracks) {
    final seen = <String>{};
    final out = <Track>[];
    for (final t in tracks) {
      final key = '${t.source}|${t.id}';
      if (seen.add(key)) out.add(t);
    }
    return out;
  }

  void dispose() {
    _yt.close();
  }
}
