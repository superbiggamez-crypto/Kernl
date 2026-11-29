import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../models/track.dart';
import '../extractor_service.dart';
import 'candidate_source.dart';
import 'ranker.dart';
import 'taste_profile.dart';

/// Context passed to the curator when selecting the next track(s).
class CurationContext {
  final Track currentTrack;
  final List<Track> queue; // current upcoming queue
  final List<Track> recentHistory; // recent plays (last 10)
  final DateTime now;
  final int timeOfDay; // hour 0-23
  final int weekday; // 0-6 (Mon=0)

  CurationContext({
    required this.currentTrack,
    required this.queue,
    required this.recentHistory,
    required this.now,
    required this.timeOfDay,
    required this.weekday,
  });
}

/// A single curated segment: one or more tracks with an explanation.
class CuratedSegment {
  final List<Track> tracks;
  final String? introText; // human-readable explanation
  final Map<String, String> reasons; // trackId -> reason
  final Map<String, dynamic> metadata; // optional DJ tool side-effects

  CuratedSegment({
    required this.tracks,
    this.introText,
    this.reasons = const {},
    this.metadata = const {},
  });
}

/// Abstract interface for curation strategies.
///
/// The default implementation ([RuleBasedCurator]) uses the [Ranker] to score
/// candidates from multiple sources and selects the next track using MMR
/// diversity. An AI DJ implementation can be swapped in later without
/// changing the rest of the app.
abstract class QueueCurator {
  /// Returns the next track(s) to play after the current context.
  ///
  /// Returns null if no recommendation is available (player should stop
  /// or stay on current track).
  Future<CuratedSegment?> curateNext(CurationContext context);

  /// Explicit entry point used by the AI DJ. Defaults to [curateNext] so
  /// existing rule-based callers keep working.
  Future<CuratedSegment?> nextSegment(CurationContext ctx) => curateNext(ctx);
}

/// Rule-based implementation of [QueueCurator].
///
/// Uses the [Ranker] to score candidates from multiple sources and selects
/// the best one using MMR diversity.
class RuleBasedCurator implements QueueCurator {
  final ExtractorService extractor;
  final TasteProfile _taste = TasteProfile.instance;
  final StreamRanker _ranker = StreamRanker();
  final http.Client _httpClient = http.Client();

  RuleBasedCurator(this.extractor);

  @override
  Future<CuratedSegment?> nextSegment(CurationContext ctx) => curateNext(ctx);

  @override
  Future<CuratedSegment?> curateNext(CurationContext context) async {
    final candidates = <CandidateTrack>[];

    // Collect candidates from YouTube (Invidious related videos)
    try {
      final ytCandidates = await _youtubeCandidates(context);
      candidates.addAll(ytCandidates);
    } catch (e) {
      // Source failure is not fatal - skip it
    }

    // Collect candidates from Deezer
    try {
      final deezerCandidates = await _deezerCandidates(context);
      candidates.addAll(deezerCandidates);
    } catch (e) {
      // Source failure is not fatal
    }

    if (candidates.isEmpty) return null;

    // Rank candidates
    final ranked = _ranker.rankCandidates(candidates, context.currentTrack);

    // Filter out recently played and disliked tracks
    final filtered = ranked.where((c) {
      final key = '${c.track.source}|${c.track.id}';
      if (_taste.recentTrackIds.contains(key)) return false;
      if (_taste.isDisliked(c.track.id, c.track.source)) return false;
      return true;
    }).toList();

    if (filtered.isEmpty) return null;

    // Take the best candidate
    final best = filtered.first;

    return CuratedSegment(
      tracks: [best.track],
      introText: best.reason.isNotEmpty ? best.reason : null,
      reasons: {best.track.id: best.reason},
    );
  }

  Future<List<CandidateTrack>> _youtubeCandidates(CurationContext context) async {
    if (context.currentTrack.source != 'youtube' ||
        context.currentTrack.id.isEmpty) return <CandidateTrack>[];

    try {
      final results = await extractor.getRelated(
        Track(
          id: context.currentTrack.id,
          source: 'youtube',
          title: context.currentTrack.title,
          artist: context.currentTrack.artist,
          duration: context.currentTrack.duration,
        ),
        limit: 10,
      );

      return results
          .where((t) => _isSongTrack(t))
          .take(10)
          .map((t) => CandidateTrack(
            track: t,
            score: 0.8,
            reason: 'Related to "${context.currentTrack.title}"',
            source: 'youtube',
          ))
          .toList();
    } catch (e) {
      return <CandidateTrack>[];
    }
  }

  Future<List<CandidateTrack>> _deezerCandidates(CurationContext context) async {
    if (context.currentTrack.source != 'youtube') return <CandidateTrack>[];

    try {
      // Search Deezer for the artist
      final searchResponse = await _httpClient
          .get(
            Uri.parse(
              'https://api.deezer.com/search?q=${Uri.encodeComponent(context.currentTrack.artist)}&limit=5',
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
      final relatedResponse = await _httpClient
          .get(
            Uri.parse(
              'https://api.deezer.com/artist/$artistId/related?limit=10',
            ),
          )
          .timeout(const Duration(seconds: 5));

      if (relatedResponse.statusCode != 200) return <CandidateTrack>[];

      final relatedData = jsonDecode(relatedResponse.body) as Map<String, dynamic>?;
      final relatedArtists = relatedData?['data'] as List<dynamic>?;

      if (relatedArtists == null || relatedArtists.isEmpty) return <CandidateTrack>[];

      // Get top tracks for each related artist
      final tracks = <CandidateTrack>[];
      for (final artist in relatedArtists.take(3)) {
        final artistId = artist['id'] as int?;
        if (artistId == null) continue;

        final topResponse = await _httpClient
            .get(
              Uri.parse(
                'https://api.deezer.com/artist/$artistId/top?limit=5',
              ),
            )
            .timeout(const Duration(seconds: 5));

        if (topResponse.statusCode != 200) continue;

        final topData = jsonDecode(topResponse.body) as Map<String, dynamic>?;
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
            reason: 'Related to "${context.currentTrack.artist}"',
            source: 'deezer',
          ));
          if (tracks.length >= 10) break;
        }
        if (tracks.length >= 10) break;
      }

      return tracks;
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
      'making of',
    ];
    if (notSongs.any(title.contains)) return false;
    return track.duration >= const Duration(seconds: 45) &&
        track.duration <= const Duration(minutes: 15);
  }
}
