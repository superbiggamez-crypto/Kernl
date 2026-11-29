import 'dart:math';

import '../../models/track.dart';
import 'candidate_source.dart';
import 'taste_profile.dart';

/// Ranks candidates using Maximal Marginal Relevance (MMR) for diversity.
/// MMR balances relevance with diversity to avoid recommending too many
/// tracks from the same artist.
class StreamRanker {
  final TasteProfile _taste = TasteProfile.instance;

  /// Rank candidates and return them in order.
  /// [candidates] are the raw candidates from sources.
  /// [seedTrack] is the current track being played.
  List<CandidateTrack> rankCandidates(
    List<CandidateTrack> candidates,
    Track seedTrack,
  ) {
    if (candidates.isEmpty) return <CandidateTrack>[];

    // Score each candidate
    final scored = <MapEntry<CandidateTrack, double>>[];
    for (final candidate in candidates) {
      final score = _scoreCandidate(candidate, seedTrack);
      scored.add(MapEntry(candidate, score));
    }

    // Sort by score descending
    scored.sort((a, b) => b.value.compareTo(a.value));

    // Apply MMR for diversity
    final result = <CandidateTrack>[];
    final remaining = <CandidateTrack>[...scored.map((e) => e.key)];

    while (remaining.isNotEmpty && result.length < 50) {
      // Select the best candidate using MMR
      CandidateTrack best = remaining.first;
      double bestScore = double.negativeInfinity;

      for (final candidate in remaining) {
        final score = _mmrScore(candidate, result);
        if (score > bestScore) {
          bestScore = score;
          best = candidate;
        }
      }

      result.add(best);
      remaining.remove(best);
    }

    return result;
  }

  double _scoreCandidate(CandidateTrack candidate, Track seedTrack) {
    final titleScore = _stringSimilarity(seedTrack.title, candidate.track.title) *
        _tokenSetRatio(seedTrack.title, candidate.track.title);
    final titleComponent = titleScore * 45;

    var artistScore = 0.0;
    for (final artist in candidate.track.artist.split(',')) {
      final artistSim = _stringSimilarity(seedTrack.artist, artist.trim());
      final artistToken = _tokenSetRatio(seedTrack.artist, artist.trim());
      final best = (artistSim + artistToken) / 2;
      if (best > artistScore) artistScore = best;
      // "- Topic" channels count as strong artist matches
      if (artist.trim().toLowerCase().contains('- topic')) {
        artistScore = (artistScore + 1.0) / 2;
      }
    }
    final artistComponent = artistScore * 30;

    var durationComponent = 0.0;
    if (seedTrack.duration > Duration.zero) {
      final diff = (candidate.track.duration - seedTrack.duration).abs().inSeconds;
      if (diff <= 3) {
        durationComponent = 20;
      } else if (diff <= 20) {
        durationComponent = 20 * (1.0 - (diff - 3) / 17);
      }
    }

    var bonus = 0.0;
    final lowerTitle = candidate.track.title.toLowerCase();
    final bonusKeywords = [
      'official audio',
      'official video',
      'official music video',
      'vevo',
    ];
    for (final kw in bonusKeywords) {
      if (lowerTitle.contains(kw) &&
          !seedTrack.title.toLowerCase().contains(kw.replaceFirst('official ', ''))) {
        bonus += 5;
        break;
      }
    }

    var penalty = 0.0;
    final penaltyKeywords = [
      'live',
      'cover',
      'karaoke',
      'instrumental',
      'sped up',
      'slowed',
      'nightcore',
      '8d',
      'remix',
      'reaction',
      'lyrics',
    ];
    for (final kw in penaltyKeywords) {
      if (lowerTitle.contains(kw) &&
          !seedTrack.title.toLowerCase().contains(kw)) {
        penalty += 10;
      }
    }

    return titleComponent + artistComponent + durationComponent + bonus - penalty;
  }

  double _mmrScore(CandidateTrack candidate, List<CandidateTrack> selected) {
    if (selected.isEmpty) return _scoreCandidate(candidate, candidate.track);

    const lambda = 0.7; // relevance weight
    final relevance = _scoreCandidate(candidate, candidate.track);

    var maxSimilarity = 0.0;
    for (final selectedTrack in selected) {
      final sim = _stringSimilarity(candidate.track.title, selectedTrack.track.title) *
          _tokenSetRatio(candidate.track.title, selectedTrack.track.title);
      if (sim > maxSimilarity) maxSimilarity = sim;
    }

    return lambda * relevance - (1 - lambda) * maxSimilarity * 100;
  }

  double _stringSimilarity(String a, String b) {
    final na = _normalize(a);
    final nb = _normalize(b);
    if (na == nb) return 1.0;
    if (na.isEmpty || nb.isEmpty) return 0.0;
    final lcs = _longestCommonSubstring(na, nb);
    final maxLen = na.length > nb.length ? na.length : nb.length;
    return lcs / maxLen;
  }

  double _tokenSetRatio(String a, String b) {
    final aTokens = _normalize(a).split(' ').where((t) => t.isNotEmpty).toSet();
    final bTokens = _normalize(b).split(' ').where((t) => t.isNotEmpty).toSet();
    if (aTokens.isEmpty && bTokens.isEmpty) return 1.0;
    if (aTokens.isEmpty || bTokens.isEmpty) return 0.0;
    final intersection = aTokens.intersection(bTokens).length;
    final union = aTokens.union(bTokens).length;
    return intersection / union;
  }

  int _longestCommonSubstring(String a, String b) {
    final dp = List.generate(a.length + 1, (_) => List.filled(b.length + 1, 0));
    var max = 0;
    for (var i = 1; i <= a.length; i++) {
      for (var j = 1; j <= b.length; j++) {
        if (a[i - 1] == b[j - 1]) {
          dp[i][j] = dp[i - 1][j - 1] + 1;
          if (dp[i][j] > max) max = dp[i][j];
        }
      }
    }
    return max;
  }

  String _normalize(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\s]+'), '').replaceAll(RegExp(r'\s+'), ' ').trim();
}
