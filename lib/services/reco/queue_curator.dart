import 'dart:math';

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
    this.reasons = const <String, String>{},
    this.metadata = const <String, dynamic>{},
  });
}

/// Abstract interface for curation strategies.
///
/// The default implementation ([RuleBasedCurator]) uses [StreamRanker] to
/// score candidates from multiple sources and enforces the recommendation
/// constraints. An AI DJ implementation can be swapped in without changing
/// the rest of the app.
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
/// Candidates come from pluggable [CandidateSource]s. Tests can inject fake
/// sources (and a [StreamRanker] backed by an in-memory [TasteProfile]) so no
/// network or platform channel is involved.
class RuleBasedCurator implements QueueCurator {
  RuleBasedCurator(
    this.extractor, {
    RecoConfig? config,
    StreamRanker? ranker,
    TasteProfile? taste,
    List<CandidateSource>? sources,
  })  : config = config ?? const RecoConfig(),
        _taste = taste ?? TasteProfile.instance,
        _ranker = ranker ?? StreamRanker(taste: taste, config: config),
        _sources = sources;

  final ExtractorService extractor;
  final RecoConfig config;
  final TasteProfile _taste;
  final StreamRanker _ranker;
  final List<CandidateSource>? _sources;

  @override
  Future<CuratedSegment?> nextSegment(CurationContext ctx) => curateNext(ctx);

  @override
  Future<CuratedSegment?> curateNext(CurationContext context) async {
    final rankContext = RankContext(
      now: context.now,
      hour: context.timeOfDay,
      weekday: context.weekday,
    );
    final candidates = await _candidates(context);
    if (candidates.isEmpty) return null;

    final ranked = _ranker.rankCandidates(
      candidates,
      context.currentTrack,
      context: rankContext,
      config: config,
    );
    if (ranked.isEmpty) return null;

    final selected = _selectSegment(ranked, context);
    if (selected.isEmpty) return null;

    final reasons = <String, String>{};
    for (final candidate in selected) {
      reasons[candidate.track.id] = _ranker.whyFor(
        candidate,
        context.currentTrack,
        context: rankContext,
        config: config,
      );
    }
    final firstReason = reasons[selected.first.track.id] ?? 'based on your taste';

    return CuratedSegment(
      tracks: selected.map((c) => c.track).toList(),
      introText: 'Why this? $firstReason',
      reasons: reasons,
      metadata: <String, dynamic>{
        'artistCap': config.maxPerArtist,
        'explorationShare': config.explorationShare,
        'exploratoryCount': selected.where(_ranker.isExploratory).length,
        'candidateCount': candidates.length,
      },
    );
  }

  Future<List<CandidateTrack>> _candidates(CurationContext context) async {
    // Deezer currently returns metadata IDs with no playable stream mapping.
    final sources = _sources ?? <CandidateSource>[
      YouTubeCandidateSource(extractor),
    ];
    final all = <CandidateTrack>[];
    for (final source in sources) {
      try {
        all.addAll(await source.candidates(
          seedTrackId: context.currentTrack.id,
          seedTitle: context.currentTrack.title,
          seedArtist: context.currentTrack.artist,
          seedSource: context.currentTrack.source,
          limit: config.maxResults,
        ));
      } catch (_) {
        // A failing source is not fatal; other sources may still respond.
      }
    }

    final blocked = <String>{
      _key(context.currentTrack),
      ...context.queue.map(_key),
      ...context.recentHistory.map(_key),
      ..._taste.recentTrackIds,
      ..._taste.notInterestedTrackIds,
    };
    final seen = <String>{};
    final seenSongs = <Track>[];
    final previouslyHeard = <Track>[
      context.currentTrack,
      ...context.queue,
      ...context.recentHistory,
    ];
    return all.where((candidate) {
      final key = _key(candidate.track);
      if (blocked.contains(key) || !seen.add(key)) return false;
      if (_taste.isDisliked(candidate.track.id, candidate.track.source)) {
        return false;
      }
      if (previouslyHeard.any((track) => isSameSong(track, candidate.track)) ||
          seenSongs.any((track) => isSameSong(track, candidate.track))) {
        return false;
      }
      seenSongs.add(candidate.track);
      return true;
    }).toList();
  }

  /// Selects the segment: a hard per-artist cap plus an exploration quota,
  /// otherwise following the ranker's order.
  List<CandidateTrack> _selectSegment(
    List<CandidateTrack> ranked,
    CurationContext context,
  ) {
    final size = min(config.segmentSize, ranked.length);
    if (size <= 0) return <CandidateTrack>[];
    final explorationTarget = min(size, (size * config.explorationShare).ceil());
    final order = <String, int>{
      for (var i = 0; i < ranked.length; i++) ranked[i].track.id: i,
    };
    final selected = <CandidateTrack>[];
    final seen = <String>{};

    void tryAdd(CandidateTrack candidate) {
      final key = _key(candidate.track);
      if (selected.length >= size || seen.contains(key)) return;
      final artist = recoArtistKey(candidate.track.artist);
      final sameArtist = selected
          .where((c) => recoArtistKey(c.track.artist) == artist)
          .length;
      if (sameArtist >= config.maxPerArtist) return;
      seen.add(key);
      selected.add(candidate);
    }

    if (explorationTarget > 0) {
      for (final candidate in ranked) {
        if (selected.length >= explorationTarget) break;
        if (_ranker.isExploratory(candidate)) tryAdd(candidate);
      }
    }
    for (final candidate in ranked) {
      if (selected.length >= size) break;
      tryAdd(candidate);
    }

    selected.sort((a, b) =>
        (order[a.track.id] ?? 0).compareTo(order[b.track.id] ?? 0));
    return selected;
  }

  static String _key(Track track) =>
      TasteProfile.trackKey(track.id, track.source);
}
