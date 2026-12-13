import 'dart:math';

import '../../models/track.dart';
import 'candidate_source.dart';
import 'taste_profile.dart';

/// All tunable weights and hard constraints used by [StreamRanker].
///
/// Scores are on a ~0-100 scale: each component produces a [0, 1] signal,
/// multiplied by its weight, then keyword bonuses/penalties and the 48-hour
/// repeat penalty are added.
class RecoConfig {
  const RecoConfig({
    this.artistAffinityWeight = 18.0,
    this.trackAffinityWeight = 12.0,
    this.coListeningWeight = 14.0,
    this.timeOfDayWeight = 8.0,
    this.weekdayWeight = 6.0,
    this.discoveryAppetiteWeight = 8.0,
    this.recencyWeight = 8.0,
    this.noveltyWeight = 10.0,
    this.seedTitleWeight = 10.0,
    this.seedArtistWeight = 10.0,
    this.durationWeight = 6.0,
    this.sourceConfidenceWeight = 4.0,
    this.keywordBonus = 4.0,
    this.keywordPenalty = 8.0,
    this.repeatPenalty48h = 60.0,
    this.repeatWindow = const Duration(hours: 48),
    this.mmrLambda = 0.7,
    this.maxPerArtist = 2,
    this.explorationShare = 0.25,
    this.maxResults = 50,
    this.segmentSize = 3,
  });

  final double artistAffinityWeight;
  final double trackAffinityWeight;
  final double coListeningWeight;
  final double timeOfDayWeight;
  final double weekdayWeight;
  final double discoveryAppetiteWeight;
  final double recencyWeight;
  final double noveltyWeight;
  final double seedTitleWeight;
  final double seedArtistWeight;
  final double durationWeight;
  final double sourceConfidenceWeight;
  final double keywordBonus;
  final double keywordPenalty;
  final double repeatPenalty48h;
  final Duration repeatWindow;
  final double mmrLambda;
  final int maxPerArtist;
  final double explorationShare;
  final int maxResults;
  final int segmentSize;

  /// Weight of a named score component (used to verify the linear formula).
  double weightFor(String component) {
    switch (component) {
      case 'artistAffinity':
        return artistAffinityWeight;
      case 'trackAffinity':
        return trackAffinityWeight;
      case 'coListening':
        return coListeningWeight;
      case 'timeOfDay':
        return timeOfDayWeight;
      case 'weekday':
        return weekdayWeight;
      case 'discoveryAppetite':
        return discoveryAppetiteWeight;
      case 'recency':
        return recencyWeight;
      case 'novelty':
        return noveltyWeight;
      case 'seedTitle':
        return seedTitleWeight;
      case 'seedArtist':
        return seedArtistWeight;
      case 'duration':
        return durationWeight;
      case 'sourceConfidence':
        return sourceConfidenceWeight;
      default:
        return 0.0;
    }
  }

  RecoConfig copyWith({
    double? artistAffinityWeight,
    double? trackAffinityWeight,
    double? coListeningWeight,
    double? timeOfDayWeight,
    double? weekdayWeight,
    double? discoveryAppetiteWeight,
    double? recencyWeight,
    double? noveltyWeight,
    double? seedTitleWeight,
    double? seedArtistWeight,
    double? durationWeight,
    double? sourceConfidenceWeight,
    double? keywordBonus,
    double? keywordPenalty,
    double? repeatPenalty48h,
    Duration? repeatWindow,
    double? mmrLambda,
    int? maxPerArtist,
    double? explorationShare,
    int? maxResults,
    int? segmentSize,
  }) =>
      RecoConfig(
        artistAffinityWeight: artistAffinityWeight ?? this.artistAffinityWeight,
        trackAffinityWeight: trackAffinityWeight ?? this.trackAffinityWeight,
        coListeningWeight: coListeningWeight ?? this.coListeningWeight,
        timeOfDayWeight: timeOfDayWeight ?? this.timeOfDayWeight,
        weekdayWeight: weekdayWeight ?? this.weekdayWeight,
        discoveryAppetiteWeight:
            discoveryAppetiteWeight ?? this.discoveryAppetiteWeight,
        recencyWeight: recencyWeight ?? this.recencyWeight,
        noveltyWeight: noveltyWeight ?? this.noveltyWeight,
        seedTitleWeight: seedTitleWeight ?? this.seedTitleWeight,
        seedArtistWeight: seedArtistWeight ?? this.seedArtistWeight,
        durationWeight: durationWeight ?? this.durationWeight,
        sourceConfidenceWeight:
            sourceConfidenceWeight ?? this.sourceConfidenceWeight,
        keywordBonus: keywordBonus ?? this.keywordBonus,
        keywordPenalty: keywordPenalty ?? this.keywordPenalty,
        repeatPenalty48h: repeatPenalty48h ?? this.repeatPenalty48h,
        repeatWindow: repeatWindow ?? this.repeatWindow,
        mmrLambda: mmrLambda ?? this.mmrLambda,
        maxPerArtist: maxPerArtist ?? this.maxPerArtist,
        explorationShare: explorationShare ?? this.explorationShare,
        maxResults: maxResults ?? this.maxResults,
        segmentSize: segmentSize ?? this.segmentSize,
      );
}

/// Time/date context for scoring. CurationContext is converted into this small
/// value object so the ranker does not depend on the curator (or the network).
class RankContext {
  const RankContext._(this.now, this.hour, this.weekday);

  factory RankContext({DateTime? now, int? hour, int? weekday}) {
    final value = now ?? DateTime.now();
    return RankContext._(
      value,
      hour ?? value.hour,
      weekday ?? value.weekday - 1,
    );
  }

  final DateTime now;
  final int hour; // 0-23
  final int weekday; // 0-6 (Monday = 0)
}

/// Full, inspectable decomposition of a candidate score.
class RecoScore {
  const RecoScore({
    required this.total,
    required this.values,
    required this.contributions,
    required this.adjustments,
    required this.penalized48h,
    required this.exploratory,
  });

  final double total;
  final Map<String, double> values;
  final Map<String, double> contributions;
  final double adjustments;
  final bool penalized48h;
  final bool exploratory;
}

/// Canonical artist key shared by the ranker and the queue curator.
String recoArtistKey(String artist) => TasteProfile.artistKey(artist);

/// Ranks candidates with a linear taste formula followed by MMR diversity, a
/// hard per-artist cap and an exploration quota.
class StreamRanker {
  StreamRanker({
    TasteProfile? taste,
    RecoConfig? config,
    DateTime Function()? clock,
  })  : _taste = taste ?? TasteProfile.instance,
        config = config ?? const RecoConfig(),
        _clock = clock ?? DateTime.now;

  final TasteProfile _taste;
  final RecoConfig config;
  final DateTime Function() _clock;

  Map<String, RecoScore> _lastScores = <String, RecoScore>{};
  Map<String, CandidateTrack> _lastCandidates = <String, CandidateTrack>{};
  Track? _lastSeed;
  RankContext? _lastContext;

  static const List<String> _bonusKeywords = <String>[
    'official audio',
    'official video',
    'official music video',
    'vevo',
  ];

  static const List<String> _penaltyKeywords = <String>[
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

  /// Scores a single candidate. Public so tests (and explanations) can
  /// inspect every term without going through MMR selection.
  RecoScore scoreCandidate(
    CandidateTrack candidate,
    Track seedTrack, {
    RankContext? context,
    RecoConfig? config,
  }) {
    final cfg = config ?? this.config;
    final ctx = context ?? RankContext(now: _clock());
    final track = candidate.track;
    final key = TasteProfile.trackKey(track.id, track.source);
    final seedKey = TasteProfile.trackKey(seedTrack.id, seedTrack.source);
    final lastPlay = _taste.lastPlayedFor(track.id, track.source);

    final novelty = _novelty(track, lastPlay, ctx);
    final appetite = _taste.discoveryAppetite;
    final recency = lastPlay == null
        ? 0.5
        : pow(
            0.5,
            max(0.0, ctx.now.difference(lastPlay).inMinutes) / (30.0 * 24 * 60),
          ).toDouble();
    final isRepeat = lastPlay != null &&
        ctx.now.difference(lastPlay) >= Duration.zero &&
        ctx.now.difference(lastPlay) < cfg.repeatWindow;

    final titleSim = _stringSimilarity(seedTrack.title, track.title) *
        _tokenSetRatio(seedTrack.title, track.title);
    final artistSim = _artistSimilarity(seedTrack.artist, track.artist);
    final durationFit = _durationFit(seedTrack.duration, track.duration);
    final coListening = key == seedKey
        ? 0.0
        : _taste.coListeningAffinity(seedKey, key);

    final values = <String, double>{
      'artistAffinity': _taste.artistAffinityFor(track.artist),
      'trackAffinity': _taste.trackAffinityFor(track.id, track.source),
      'coListening': coListening,
      'timeOfDay': _taste.hourAffinity(ctx.hour),
      'weekday': _taste.weekdayAffinity(ctx.weekday),
      'discoveryAppetite': 1.0 - (appetite - novelty).abs(),
      'recency': _clamp01(recency),
      'novelty': novelty,
      'seedTitle': _clamp01(titleSim),
      'seedArtist': _clamp01(artistSim),
      'duration': durationFit,
      'sourceConfidence': _clamp01(candidate.score),
    };

    final contributions = <String, double>{
      for (final entry in values.entries)
        entry.key: entry.value * cfg.weightFor(entry.key),
    };
    final weightedSum = contributions.values.fold<double>(
      0.0,
      (sum, value) => sum + value,
    );
    final adjustments = _keywordAdjustment(track.title, seedTrack.title, cfg) -
        (isRepeat ? cfg.repeatPenalty48h : 0.0);

    return RecoScore(
      total: weightedSum + adjustments,
      values: values,
      contributions: contributions,
      adjustments: adjustments,
      penalized48h: isRepeat,
      exploratory: isExploratory(candidate),
    );
  }

  double _novelty(Track track, DateTime? lastPlay, RankContext ctx) {
    final knownTrack = _taste.hasTrackHistory(track.id, track.source);
    final knownArtist = _taste.hasArtistHistory(track.artist);
    if (!knownTrack && !knownArtist) return 1.0;
    if (!knownTrack) return 0.75;
    if (!knownArtist) return 0.6;
    if (lastPlay == null) return 0.5;
    final days = max(0, ctx.now.difference(lastPlay).inDays);
    return _clamp01(days / 30.0);
  }

  double _keywordAdjustment(String title, String seedTitle, RecoConfig cfg) {
    final lower = title.toLowerCase();
    final seedLower = seedTitle.toLowerCase();
    var bonus = 0.0;
    for (final keyword in _bonusKeywords) {
      if (lower.contains(keyword) &&
          !seedLower.contains(keyword.replaceFirst('official ', ''))) {
        bonus = cfg.keywordBonus;
        break;
      }
    }
    var penalty = 0.0;
    for (final keyword in _penaltyKeywords) {
      if (lower.contains(keyword) && !seedLower.contains(keyword)) {
        penalty += cfg.keywordPenalty;
      }
    }
    return bonus - penalty;
  }

  /// True when neither the track nor its artist is in listening history.
  bool isExploratory(CandidateTrack candidate) =>
      _taste.isExploratory(candidate.track);

  /// Ranks candidates and returns them in MMR order. The positional API is
  /// unchanged; [context], [config] and the clock are optional overrides.
  List<CandidateTrack> rankCandidates(
    List<CandidateTrack> candidates,
    Track seedTrack, {
    RankContext? context,
    RecoConfig? config,
  }) {
    if (candidates.isEmpty) return <CandidateTrack>[];
    final cfg = config ?? this.config;
    final ctx = context ?? RankContext(now: _clock());

    final scored = <MapEntry<CandidateTrack, RecoScore>>[];
    for (final candidate in candidates) {
      if (_taste.isNotInterested(candidate.track.id, candidate.track.source)) {
        continue;
      }
      scored.add(MapEntry(
        candidate,
        scoreCandidate(candidate, seedTrack, context: ctx, config: cfg),
      ));
    }
    scored.sort((a, b) => b.value.total.compareTo(a.value.total));

    _lastSeed = seedTrack;
    _lastContext = ctx;
    _lastScores = <String, RecoScore>{
      for (final entry in scored) entry.key.track.id: entry.value,
    };
    _lastCandidates = <String, CandidateTrack>{
      for (final entry in scored) entry.key.track.id: entry.key,
    };

    final result = <CandidateTrack>[];
    final remaining = List<MapEntry<CandidateTrack, RecoScore>>.from(scored);
    while (remaining.isNotEmpty && result.length < cfg.maxResults) {
      MapEntry<CandidateTrack, RecoScore>? best;
      var bestMmr = double.negativeInfinity;
      for (final entry in remaining) {
        if (_artistCount(result, entry.key.track) >= cfg.maxPerArtist) continue;
        final similarity = _maxSimilarity(entry.key.track, result);
        final mmr = cfg.mmrLambda * entry.value.total -
            (1.0 - cfg.mmrLambda) * similarity * 100.0;
        if (best == null || mmr > bestMmr) {
          best = entry;
          bestMmr = mmr;
        }
      }
      if (best == null) break;
      result.add(best.key);
      remaining.remove(best);
    }

    _enforceExploration(result, remaining, seedTrack, ctx, cfg);
    return result;
  }

  void _enforceExploration(
    List<CandidateTrack> result,
    List<MapEntry<CandidateTrack, RecoScore>> remaining,
    Track seed,
    RankContext ctx,
    RecoConfig cfg,
  ) {
    if (cfg.explorationShare <= 0 || result.isEmpty) return;
    final target = min(
      result.length,
      (result.length * cfg.explorationShare).ceil(),
    );

    while (_exploratoryCount(result) < target) {
      var victimIndex = -1;
      var victimScore = double.infinity;
      for (var i = 0; i < result.length; i++) {
        if (isExploratory(result[i])) continue;
        final score = _lastScores[result[i].track.id]?.total ?? 0.0;
        if (score < victimScore) {
          victimScore = score;
          victimIndex = i;
        }
      }
      if (victimIndex < 0) break;

      var bestIndex = -1;
      var bestScore = double.negativeInfinity;
      for (var i = 0; i < remaining.length; i++) {
        final candidate = remaining[i].key;
        if (!isExploratory(candidate)) continue;
        if (_artistCount(result, candidate.track) >= cfg.maxPerArtist) continue;
        if (remaining[i].value.total > bestScore) {
          bestScore = remaining[i].value.total;
          bestIndex = i;
        }
      }
      if (bestIndex < 0) break;

      final victim = result.removeAt(victimIndex);
      final chosen = remaining.removeAt(bestIndex);
      result.insert(
        victimIndex < result.length ? victimIndex : result.length,
        chosen.key,
      );
      remaining.add(
        MapEntry<CandidateTrack, RecoScore>(
          victim,
          _lastScores[victim.track.id] ?? chosen.value,
        ),
      );
    }
  }

  int _exploratoryCount(List<CandidateTrack> tracks) =>
      tracks.where(isExploratory).length;

  int _artistCount(List<CandidateTrack> tracks, Track track) {
    final artist = recoArtistKey(track.artist);
    return tracks.where((t) => recoArtistKey(t.track.artist) == artist).length;
  }

  double _maxSimilarity(Track track, List<CandidateTrack> selected) {
    var maxSimilarity = 0.0;
    for (final other in selected) {
      final sim = _stringSimilarity(track.title, other.track.title) *
          _tokenSetRatio(track.title, other.track.title);
      if (sim > maxSimilarity) maxSimilarity = sim;
    }
    return _clamp01(maxSimilarity);
  }

  /// Human-readable explanation for a previously ranked track id.
  /// Used by the curator to produce real "Why this?" reasons.
  String why(String trackId) {
    final candidate = _lastCandidates[trackId];
    final score = _lastScores[trackId];
    final seed = _lastSeed;
    if (candidate == null || score == null || seed == null) {
      return 'A fresh pick for your queue.';
    }
    return _buildReason(candidate, score, seed);
  }

  /// Explanation for a candidate without needing a prior [rankCandidates].
  String whyFor(
    CandidateTrack candidate,
    Track seed, {
    RankContext? context,
    RecoConfig? config,
  }) {
    final score = scoreCandidate(candidate, seed, context: context, config: config);
    return _buildReason(candidate, score, seed);
  }

  /// Raw component values from the most recent ranking (null if not ranked).
  Map<String, double>? lastBreakdown(String trackId) =>
      _lastScores[trackId]?.values;

  String _buildReason(CandidateTrack candidate, RecoScore score, Track seed) {
    final track = candidate.track;
    final contributions = score.contributions.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final parts = <String>[];
    for (final entry in contributions) {
      if (entry.value < 1.0) continue;
      final phrase = _reasonPhrase(entry.key, track, seed, score);
      if (phrase.isNotEmpty) parts.add(phrase);
      if (parts.length >= 2) break;
    }
    if (parts.isEmpty) {
      return 'A fresh pick similar to "${seed.displayTitle}".';
    }
    return 'Because ${parts.join(' and ')}';
  }

  String _reasonPhrase(
    String component,
    Track track,
    Track seed,
    RecoScore score,
  ) {
    switch (component) {
      case 'artistAffinity':
        return score.values[component]! > 0.6
            ? 'you often listen to ${track.displayArtist}'
            : '';
      case 'trackAffinity':
        return score.values[component]! > 0.6
            ? 'you have enjoyed this track before'
            : '';
      case 'coListening':
        return score.values[component]! > 0.2
            ? 'it fits with "${seed.displayTitle}"'
            : '';
      case 'timeOfDay':
        return score.values[component]! > 0.6
            ? 'it suits your listening at this hour'
            : '';
      case 'weekday':
        return score.values[component]! > 0.6
            ? 'it fits your weekday routine'
            : '';
      case 'discoveryAppetite':
        return score.values[component]! > 0.6
            ? 'it matches how much you explore'
            : '';
      case 'recency':
        return score.values[component]! > 0.6
            ? 'it has been a while since you heard it'
            : '';
      case 'novelty':
        return score.values[component]! > 0.6
            ? 'it is new to your library'
            : '';
      case 'seedTitle':
        return score.values[component]! > 0.4
            ? 'it sounds like "${seed.displayTitle}"'
            : '';
      case 'seedArtist':
        return score.values[component]! > 0.4
            ? 'it is close to ${seed.displayArtist}'
            : '';
      case 'duration':
        return score.values[component]! > 0.7
            ? 'it has a similar length'
            : '';
      default:
        return '';
    }
  }

  double _artistSimilarity(String seedArtist, String candidateArtist) {
    var best = 0.0;
    for (final artist in candidateArtist.split(',')) {
      final trimmed = artist.trim();
      final sim = (_stringSimilarity(seedArtist, trimmed) +
              _tokenSetRatio(seedArtist, trimmed)) /
          2.0;
      if (sim > best) best = sim;
      if (trimmed.toLowerCase().contains('- topic')) {
        best = max(best, 0.85);
      }
    }
    return _clamp01(best);
  }

  double _durationFit(Duration seed, Duration candidate) {
    if (seed <= Duration.zero) return 0.0;
    final diff = (candidate - seed).abs().inSeconds;
    if (diff <= 3) return 1.0;
    if (diff <= 20) return 1.0 - (diff - 3) / 17.0;
    return 0.0;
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
    final dp = List.generate(a.length + 1, (_) => List<int>.filled(b.length + 1, 0));
    var maxLength = 0;
    for (var i = 1; i <= a.length; i++) {
      for (var j = 1; j <= b.length; j++) {
        if (a[i - 1] == b[j - 1]) {
          dp[i][j] = dp[i - 1][j - 1] + 1;
          if (dp[i][j] > maxLength) maxLength = dp[i][j];
        }
      }
    }
    return maxLength;
  }

  String _normalize(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9\s]+'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static double _clamp01(double value) => value < 0.0
      ? 0.0
      : value > 1.0
          ? 1.0
          : value;
}
