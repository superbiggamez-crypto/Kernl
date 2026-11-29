import 'dart:async';

import '../../models/track.dart';
import '../../services/extractor_service.dart';
import 'import_models.dart';

/// Score thresholds.
const _kMatchThreshold = 75;
const _kLowConfidenceThreshold = 50;

/// Cleans a title for querying: removes feat./ft., parenthetical years,
/// radio edit, remaster, etc. Keeps brackets that are part of the original
/// title (e.g. a remix that IS the original).
String _cleanTitleForQuery(String title) {
  var cleaned = title;
  // Remove feat. / ft. artists.
  cleaned = cleaned.replaceAll(RegExp(r'\s*\(?(feat\.?|ft\.?)[^)]*\)?', caseSensitive: false), '');
  // Remove year in parentheses/brackets: (2011), [2011], - 2011.
  cleaned = cleaned.replaceAll(RegExp(r'\s*[\(\[\-]\s*\d{4}\s*[\)\]]', caseSensitive: false), '');
  // Remove common suffixes.
  cleaned = cleaned.replaceAll(RegExp(r'\s*[-–]\s*(radio edit|remaster|remastered|single version|album version)\b', caseSensitive: false), '');
  return cleaned.trim();
}

/// Normalises a string for comparison: lowercase, strip accents/punctuation.
String _normalise(String s) {
  final lower = s.toLowerCase();
  final stripped = lower.replaceAll(RegExp(r'[^a-z0-9\s]+'), '');
  return stripped.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// Token-set ratio: size of intersection / size of union (0.0 to 1.0).
double _tokenSetRatio(String a, String b) {
  final aTokens = _normalise(a).split(' ').where((t) => t.isNotEmpty).toSet();
  final bTokens = _normalise(b).split(' ').where((t) => t.isNotEmpty).toSet();
  if (aTokens.isEmpty && bTokens.isEmpty) return 1.0;
  if (aTokens.isEmpty || bTokens.isEmpty) return 0.0;
  final intersection = aTokens.intersection(bTokens).length;
  final union = aTokens.union(bTokens).length;
  return intersection / union;
}

/// Levenshtein-based similarity (0.0 to 1.0).
double _stringSimilarity(String a, String b) {
  final na = _normalise(a);
  final nb = _normalise(b);
  if (na == nb) return 1.0;
  if (na.isEmpty || nb.isEmpty) return 0.0;
  // Simple ratio based on longest common substring length.
  final lcs = _longestCommonSubstring(na, nb);
  final maxLen = na.length > nb.length ? na.length : nb.length;
  return lcs / maxLen;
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

/// Whether the original title already contains a keyword (so we don't
/// penalise a match that shares it).
bool _originalContains(String original, String keyword) {
  return _normalise(original).contains(_normalise(keyword));
}

/// Scores a candidate track 0-100 against an ImportedTrack.
double _scoreCandidate(
  ImportedTrack source,
  Track candidate, {
  required String originalTitle,
}) {
  // Title similarity (45%).
  final titleScore = _stringSimilarity(source.title, candidate.title) *
      _tokenSetRatio(source.title, candidate.title);
  final titleComponent = titleScore * 45;

  // Artist match (30%).
  var artistScore = 0.0;
  for (final artist in source.artists) {
    final candidateArtist = candidate.displayArtist;
    final artistSim = _stringSimilarity(artist, candidateArtist);
    final artistToken = _tokenSetRatio(artist, candidateArtist);
    final best = (artistSim + artistToken) / 2;
    if (best > artistScore) artistScore = best;
    // "- Topic" channels count as strong artist matches.
    if (candidateArtist.toLowerCase().contains('- topic')) {
      artistScore = (artistScore + 1.0) / 2;
    }
  }
  final artistComponent = artistScore * 30;

  // Duration closeness (20%).
  var durationComponent = 0.0;
  if (source.duration != null && candidate.duration > Duration.zero) {
    final diff = (candidate.duration - source.duration!).abs().inSeconds;
    if (diff <= 3) {
      durationComponent = 20;
    } else if (diff <= 20) {
      durationComponent = 20 * (1.0 - (diff - 3) / 17);
    }
  }

  // Penalties for remixes/live/covers unless original also contains them.
  var penalty = 0.0;
  final lowerTitle = source.title.toLowerCase();
  final lowerCandidate = candidate.title.toLowerCase();

  final penaltyKeywords = <String>[
    'live', 'cover', 'karaoke', 'instrumental', 'sped up', 'slowed',
    'nightcore', '8d', 'remix', 'reaction', 'lyrics',
  ];
  for (final kw in penaltyKeywords) {
    if (lowerCandidate.contains(kw) && !_originalContains(source.title, kw)) {
      penalty += 10;
    }
  }

  // Bonuses.
  var bonus = 0.0;
  final bonusKeywords = <String>['official audio', 'official video', 'provided to youtube'];
  for (final kw in bonusKeywords) {
    if (lowerCandidate.contains(kw) && !lowerTitle.contains(kw.replaceFirst('official ', ''))) {
      bonus += 5;
    }
  }

  final raw = titleComponent + artistComponent + durationComponent + bonus - penalty;
  return raw.clamp(0.0, 100.0);
}

/// Result of matching one ImportedTrack.
class MatchResult {
  final ImportedTrack source;
  final Track? match;
  final double score;
  final MatchConfidence confidence;

  MatchResult({
    required this.source,
    this.match,
    required this.score,
    required this.confidence,
  });

  bool get isMatched => confidence == MatchConfidence.matched;
  bool get needsReview => confidence == MatchConfidence.lowConfidence;
  bool get notFound => confidence == MatchConfidence.notFound;
}

enum MatchConfidence { matched, lowConfidence, notFound }

MatchConfidence _classify(double score) {
  if (score >= _kMatchThreshold) return MatchConfidence.matched;
  if (score >= _kLowConfidenceThreshold) return MatchConfidence.lowConfidence;
  return MatchConfidence.notFound;
}

/// Matches imported tracks against the available catalog.
class TrackMatcher {
  TrackMatcher(this.extractor);

  final ExtractorService extractor;

  /// Cache: "source|sourceId" or "normalised artist|title" -> MatchResult.
  final Map<String, MatchResult> _cache = <String, MatchResult>{};

  /// Concurrency limit for simultaneous searches.
  static const int _kConcurrency = 3;

  /// Matches a list of imported tracks.
  Future<List<MatchResult>> matchAll(List<ImportedTrack> tracks,
      {void Function(int matched, int total)? onProgress}) async {
    final results = <MatchResult>[];
    final semaphore = Semaphore(_kConcurrency);

    await Future.wait(tracks.map((track) async {
      await semaphore.acquire();
      try {
        final result = await _matchOne(track);
        results.add(result);
        onProgress?.call(results.length, tracks.length);
      } finally {
        semaphore.release();
      }
    }));

    // Preserve original order.
    return tracks.map((t) => results.firstWhere((r) => r.source == t)).toList();
  }

  Future<MatchResult> _matchOne(ImportedTrack source) async {
    final cacheKey = 'source|${source.sourceId ?? source.queryString}';
    final cached = _cache[cacheKey];
    if (cached != null) {
      return MatchResult(
        source: source,
        match: cached.match,
        score: cached.score,
        confidence: cached.confidence,
      );
    }

    final query = '${source.primaryArtist} ${_cleanTitleForQuery(source.title)}';

    // Search YouTube via Invidious first.
    List<Track> candidates = <Track>[];
    try {
      candidates = await extractor.searchYouTubeMusic(query).timeout(
        const Duration(seconds: 8),
      );
    } catch (_) {
      candidates = <Track>[];
    }

    // If YouTube's best score is low, try SoundCloud as second pass.
    double bestScore = 0;
    Track? bestMatch;
    for (final c in candidates) {
      final s = _scoreCandidate(source, c, originalTitle: source.title);
      if (s > bestScore) {
        bestScore = s;
        bestMatch = c;
      }
    }

    if (bestScore < _kMatchThreshold) {
      try {
        final scCandidates = await extractor.searchSoundCloud(query).timeout(
          const Duration(seconds: 8),
        );
        for (final c in scCandidates) {
          final s = _scoreCandidate(source, c, originalTitle: source.title);
          if (s > bestScore) {
            bestScore = s;
            bestMatch = c;
          }
        }
      } catch (_) {}
    }

    final confidence = _classify(bestScore);
    final result = MatchResult(
      source: source,
      match: bestMatch,
      score: bestScore,
      confidence: confidence,
    );
    _cache[cacheKey] = result;
    return result;
  }
}

/// Simple semaphore for limiting concurrency.
class Semaphore {
  Semaphore(int count) : _count = count, _available = count;

  final int _count;
  int _available;
  final _queue = <Completer<void>>[];

  @override
  String toString() => 'Semaphore($_available/$_count)';

  Future<void> acquire() async {
    if (_available > 0) {
      _available--;
      return;
    }
    final completer = Completer<void>();
    _queue.add(completer);
    return completer.future;
  }

  void release() {
    if (_queue.isNotEmpty) {
      _queue.first.complete();
      _queue.removeAt(0);
    } else {
      _available++;
    }
  }
}
