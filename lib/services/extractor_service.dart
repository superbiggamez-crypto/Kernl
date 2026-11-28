import 'dart:convert';
import 'dart:typed_data';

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
  /// Get one from the SoundCloud embedded player page (F12 → Network → play a song → look for client_id=).
  String soundCloudClientId = '';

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
  // YouTube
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
          artworkURL: null,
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

    // Get stream manifest
    final manifest = await _yt.videos.streamsClient.getManifest(videoId);
    final audioStreams = manifest.audioOnly;

    if (audioStreams.isEmpty) {
      throw ExtractionException(
        'No audio stream available for "${track.title}". '
        'This video may be restricted or region-blocked.',
      );
    }

    // Select best audio stream based on quality preference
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
      throw ExtractionException(
        'No playable audio stream for "${track.title}".',
      );
    }

    final streamUrl = best.url.toString();
    debugPrint('[ExtractorService] YouTube stream resolved: ${track.title} → ${streamUrl.substring(0, min(streamUrl.length, 80))}...');

    return streamUrl;
  }

  VideoId _youTubeVideoId(Track track) {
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
    final response = await http.get(uri);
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
    final request = http.Request('GET', uri);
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

  void dispose() {
    _yt.close();
  }
}

int min(int a, int b) => a < b ? a : b;
