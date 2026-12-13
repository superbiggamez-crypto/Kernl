import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../models/track.dart';
import '../extractor_service.dart';

/// A candidate track found by a recommendation source.
class CandidateTrack {
  final Track track;
  final double score; // raw score before ranking (0-1)
  final String reason; // human-readable reason (e.g. "Because you like Artist")
  final String source; // 'youtube', 'deezer', 'soundcloud', 'manual'

  const CandidateTrack({
    required this.track,
    required this.score,
    required this.reason,
    required this.source,
  });
}

/// Abstract base for candidate sources that provide tracks for recommendations.
abstract class CandidateSource {
  /// Name of the source for logging/debugging.
  String get name;

  /// Returns candidate tracks for the given seed track or query.
  /// Returns an empty list if no candidates are available.
  Future<List<CandidateTrack>> candidates({
    required String? seedTrackId,
    required String seedTitle,
    required String seedArtist,
    required String seedSource,
    int limit,
  });
}

/// YouTube candidate source: uses Invidious /api/v1/videos/{id} related videos.
class YouTubeCandidateSource extends CandidateSource {
  final ExtractorService extractor;

  YouTubeCandidateSource(this.extractor);

  @override
  String get name => 'youtube';

  @override
  Future<List<CandidateTrack>> candidates({
    required String? seedTrackId,
    required String seedTitle,
    required String seedArtist,
    required String seedSource,
    int limit = 20,
  }) async {
    if (seedSource != 'youtube' || seedTrackId == null) return <CandidateTrack>[];

    try {
      final results = await extractor.getRelated(
        Track(
          id: seedTrackId,
          source: 'youtube',
          title: seedTitle,
          artist: seedArtist,
          duration: const Duration(minutes: 3),
        ),
        limit: limit * 2, // fetch extra to filter
      );

      return results
          .where((t) => _isSongTrack(t))
          .take(limit)
          .map((t) => CandidateTrack(
            track: t,
            score: 0.8, // YouTube related videos are high confidence
            reason: 'Related to "$seedTitle"',
            source: 'youtube',
          ))
          .toList();
    } catch (e) {
      return <CandidateTrack>[];
    }
  }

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
    return track.duration >= const Duration(seconds: 45) &&
        track.duration <= const Duration(minutes: 15);
  }
}

/// Deezer candidate source: uses public Deezer API (no key required).
class DeezerCandidateSource extends CandidateSource {
  final http.Client _client;

  DeezerCandidateSource({http.Client? client}) : _client = client ?? http.Client();

  @override
  String get name => 'deezer';

  @override
  Future<List<CandidateTrack>> candidates({
    required String? seedTrackId,
    required String seedTitle,
    required String seedArtist,
    required String seedSource,
    int limit = 20,
  }) async {
    try {
      // Search for the artist on Deezer
      final searchResponse = await _client
          .get(
            Uri.parse(
              'https://api.deezer.com/search?q=${Uri.encodeComponent(seedArtist)}&limit=5',
            ),
          )
          .timeout(const Duration(seconds: 5));

      if (searchResponse.statusCode != 200) return <CandidateTrack>[];

      final searchData = jsonDecode(searchResponse.body) as Map<String, dynamic>?;
      final data = searchData?['data'] as List<dynamic>?;
      if (data == null || data.isEmpty) return <CandidateTrack>[];

      // Get the first artist's ID
      final artistId = data[0]['artist']?['id'] as int?;
      if (artistId == null) return <CandidateTrack>[];

      // Get related artists from Deezer
      final relatedResponse = await _client
          .get(
            Uri.parse(
              'https://api.deezer.com/artist/$artistId/related?limit=10',
            ),
          )
          .timeout(const Duration(seconds: 5));

      if (relatedResponse.statusCode != 200) return <CandidateTrack>[];

      final relatedData = _safeJsonDecode(relatedResponse.body);
      final relatedArtists = relatedData?['data'] as List<dynamic>?;

      if (relatedArtists == null || relatedArtists.isEmpty) return <CandidateTrack>[];

      // Get top tracks for each related artist
      final tracks = <CandidateTrack>[];
      for (final artist in relatedArtists.take(3)) {
        final artistId = artist['id'] as int?;
        if (artistId == null) continue;

        final topResponse = await _client
            .get(
              Uri.parse(
                'https://api.deezer.com/artist/$artistId/top?limit=5',
              ),
            )
            .timeout(const Duration(seconds: 5));

        if (topResponse.statusCode != 200) continue;

        final topData = _safeJsonDecode(topResponse.body);
        final topTracks = topData?['data'] as List<dynamic>?;
        if (topTracks == null) continue;

        for (final track in topTracks.take(3)) {
          final duration = track['duration'] as int? ?? 0;
          if (duration < 45 || duration > 900) continue; // 45s to 15min

          tracks.add(CandidateTrack(
            track: Track(
              id: track['id'].toString(),
              source: 'deezer',
              title: track['title'] ?? 'Untitled',
              artist: track['artist']?['name'] ?? 'Unknown artist',
              duration: Duration(seconds: duration),
              artworkUrl: track['album']?['cover_medium'] as String?,
            ),
            score: 0.6, // Deezer related artists are medium confidence
            reason: 'Related to "$seedArtist"',
            source: 'deezer',
          ));
          if (tracks.length >= limit) break;
        }
        if (tracks.length >= limit) break;
      }

      return tracks;
    } catch (e) {
      return <CandidateTrack>[];
    }
  }

  /// Safely decode JSON, returning null on failure.
  dynamic _safeJsonDecode(String body) {
    try {
      return jsonDecode(body);
    } catch (_) {
      return null;
    }
  }
}

/// Aggregate candidate source that combines multiple sources.
class AggregatedCandidateSource extends CandidateSource {
  final List<CandidateSource> _sources;

  AggregatedCandidateSource(this._sources);

  @override
  String get name => 'aggregated';

  @override
  Future<List<CandidateTrack>> candidates({
    required String? seedTrackId,
    required String seedTitle,
    required String seedArtist,
    required String seedSource,
    int limit = 20,
  }) async {
    final futures = _sources.map((source) => source.candidates(
      seedTrackId: seedTrackId,
      seedTitle: seedTitle,
      seedArtist: seedArtist,
      seedSource: seedSource,
      limit: limit,
    ));

    final results = await Future.wait(futures);
    final all = <CandidateTrack>[];
    for (final result in results) {
      all.addAll(result);
    }

    // Dedup by track id+source
    final seen = <String>{};
    return all.where((c) {
      final key = '${c.track.source}|${c.track.id}';
      if (seen.contains(key)) return false;
      seen.add(key);
      return true;
    }).toList();
  }
}
