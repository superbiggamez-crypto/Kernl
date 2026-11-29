import 'dart:math';

import '../../models/track.dart';
import 'listening_log.dart';

/// Derived taste signals cached from listening history.
///
/// The cache is rebuilt on first use and then after every
/// [recomputeAfterPlays] new events, so recommendation scoring never walks a
/// growing event list on every candidate.
class TasteProfile {
  TasteProfile({
    ListeningLog? log,
    DateTime Function()? clock,
  })  : _log = log ?? listeningLog,
        _clock = clock ?? DateTime.now;

  static final TasteProfile instance = TasteProfile();

  /// Number of new plays that triggers a cache rebuild.
  static const int recomputeAfterPlays = 10;

  /// Half-life in days for taste decay. After 30 days, a play counts half as much.
  static const double _halfLifeDays = 30.0;

  /// Score weights for different listen outcomes.
  static const double _weightCompleted = 1.0; // listened to >= 80%
  static const double _weightSkippedEarly = -1.0; // skipped < 30s
  static const double _weightSkippedMid = -0.5; // skipped 30s-80%
  static const double _weightReplayed = 0.5; // played again
  static const double _weightAddedToPlaylist = 0.5; // added to playlist
  static const double _weightNotInterested = -2.0; // explicit negative feedback

  final ListeningLog _log;
  final DateTime Function() _clock;

  _TasteSnapshot? _snapshot;
  int _eventsAtLastCompute = 0;
  int _recomputeCount = 0;

  /// How many times the cached snapshot has been rebuilt (observable in tests).
  int get recomputeCount => _recomputeCount;

  /// True when at least [recomputeAfterPlays] events arrived since last build.
  bool get needsRecompute {
    final delta = (_log.events.length - _eventsAtLastCompute).abs();
    return _snapshot == null || delta >= recomputeAfterPlays;
  }

  /// Rebuilds the cached profile. Callers normally do not need to do this;
  /// queries call [ensureFresh] which honours the ~10-play trigger.
  void recompute({bool force = false}) {
    if (!force && !needsRecompute) return;
    final events = _log.events;
    final now = _clock();
    final ascending = events.reversed.toList();
    final artistScores = <String, double>{};
    final trackScores = <String, double>{};
    final hourCounts = <int, double>{};
    final weekdayCounts = <int, double>{};
    final coCounts = <String, Map<String, int>>{};
    final lastPlayed = <String, DateTime>{};
    final artistByTrack = <String, String>{};
    final notInterested = <String>{};
    final liked = <String>{};
    final skipped = <String>{};
    final recent = <String>{};
    final knownTracks = <String>{};
    final knownArtists = <String>{};

    var noveltyWeighted = 0.0;
    var noveltyWeight = 0.0;
    final dayGroups = <String, List<String>>{};

    for (final event in ascending) {
      final key = trackKey(event.trackId, event.source);
      final artist = artistKey(event.artist);
      final score = _eventScore(event, now);
      final decay = _decay(event.lastPlayed, now);

      artistScores[artist] = (artistScores[artist] ?? 0.0) + score * decay;
      trackScores[key] = (trackScores[key] ?? 0.0) + score * decay;
      artistByTrack[key] = artist;
      final previous = lastPlayed[key];
      if (previous == null || event.lastPlayed.isAfter(previous)) {
        lastPlayed[key] = event.lastPlayed;
      }

      if (event.notInterested) notInterested.add(key);
      if (event.completedPlay) liked.add(key);
      if (event.skippedEarly) skipped.add(key);
      if (now.difference(event.lastPlayed).inHours >= 0 &&
          now.difference(event.lastPlayed).inHours < 48) {
        recent.add(key);
      }

      final positive = max(0.0, score) * decay;
      if (positive > 0) {
        hourCounts[event.lastPlayed.hour] =
            (hourCounts[event.lastPlayed.hour] ?? 0.0) + positive;
        final weekday = event.lastPlayed.weekday - 1;
        weekdayCounts[weekday] = (weekdayCounts[weekday] ?? 0.0) + positive;
      }

      final weight = max(0.1, positive);
      final isNewTrack = knownTracks.add(key);
      final isNewArtist = knownArtists.add(artist);
      final novelty = ((isNewTrack ? 1.0 : 0.0) + (isNewArtist ? 1.0 : 0.0)) / 2.0;
      noveltyWeighted += novelty * weight;
      noveltyWeight += weight;

      // Co-listening is approximated by plays sharing a day and surface.
      final group = '${_dayKey(event.lastPlayed)}|${event.surface}';
      final groupTracks = dayGroups.putIfAbsent(group, () => <String>[]);
      if (!groupTracks.contains(key) && groupTracks.length < 25) {
        groupTracks.add(key);
      }
    }

    for (final groupTracks in dayGroups.values) {
      for (var i = 0; i < groupTracks.length; i++) {
        for (var j = i + 1; j < groupTracks.length; j++) {
          _addCoListening(coCounts, groupTracks[i], groupTracks[j]);
          _addCoListening(coCounts, groupTracks[j], groupTracks[i]);
        }
      }
    }

    final appetite = noveltyWeight == 0.0
        ? 0.35
        : _clampDouble(0.2 + 0.6 * (noveltyWeighted / noveltyWeight), 0.05, 0.95);

    _snapshot = _TasteSnapshot(
      artistScores: artistScores,
      trackScores: trackScores,
      hourCounts: hourCounts,
      weekdayCounts: weekdayCounts,
      coCounts: coCounts,
      lastPlayed: lastPlayed,
      artistByTrack: artistByTrack,
      notInterested: notInterested,
      liked: liked,
      skipped: skipped,
      recent: recent,
      discoveryAppetite: appetite,
      eventCount: events.length,
    );
    _eventsAtLastCompute = events.length;
    _recomputeCount++;
  }

  /// Rebuilds if the ~10-play trigger fired. Returns true when rebuilt.
  bool ensureFresh() {
    if (!needsRecompute) return false;
    recompute(force: true);
    return true;
  }

  double _eventScore(ListeningEvent event, DateTime now) {
    if (event.notInterested) return _weightNotInterested;
    if (event.completedPlay) {
      return _weightCompleted;
    } else if (event.skippedEarly) {
      return _weightSkippedEarly;
    } else if (event.listenPercent < 80.0) {
      return _weightSkippedMid;
    }
    var score = 0.3;
    if (event.replayed) score += _weightReplayed;
    if (event.addedToPlaylist) score += _weightAddedToPlaylist;
    return score;
  }

  double _decay(DateTime playedAt, DateTime now) {
    final daysOld = max(0.0, now.difference(playedAt).inMinutes / (24.0 * 60.0));
    return pow(0.5, daysOld / _halfLifeDays).toDouble();
  }

  static void _addCoListening(
    Map<String, Map<String, int>> graph,
    String from,
    String to,
  ) {
    final edges = graph.putIfAbsent(from, () => <String, int>{});
    edges[to] = (edges[to] ?? 0) + 1;
  }

  static String trackKey(String trackId, String source) => '$source|$trackId';

  /// Canonical artist key used by the co-listening graph and affinity maps.
  static String artistKey(String artist) {
    var value = artist.toLowerCase().trim();
    value = value.split(RegExp(r'\s+(?:feat\.?|ft\.?|with|&)\s+')).first;
    value = value.split(',').first;
    value = value.replaceAll(RegExp(r'[^a-z0-9\s]'), ' ');
    return value.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String _dayKey(DateTime value) =>
      '${value.year}-${value.month}-${value.day}';

  static double _clampDouble(double value, double min, double max) =>
      value < min ? min : value > max ? max : value;

  static double _normalizedAffinity(double raw) =>
      _clampDouble((raw + 5.0) / 10.0, 0.0, 1.0);

  _TasteSnapshot get _profile {
    ensureFresh();
    return _snapshot!;
  }

  /// Computes an artist affinity score from listening history.
  ///
  /// Compatibility API: [trackId] is matched against event track ids (as in
  /// the original implementation). Use [artistAffinityFor] for a score keyed
  /// by artist name, which is what the ranker needs.
  double artistAffinity(String trackId, String source) {
    var score = 0.0;
    final now = _clock();
    for (final event in _log.events) {
      if (event.trackId != trackId || event.source != source) continue;
      score += _eventScore(event, now) * _decay(event.lastPlayed, now);
    }
    return _clampDouble(score, -5.0, 5.0);
  }

  /// Computes a track affinity score from listening history.
  /// Higher = more the user likes this track.
  double trackAffinity(String trackId, String source) {
    var score = 0.0;
    final now = _clock();
    for (final event in _log.events) {
      if (event.trackId != trackId || event.source != source) continue;
      score += _eventScore(event, now) * _decay(event.lastPlayed, now);
    }
    return _clampDouble(score, -5.0, 5.0);
  }

  /// Artist-name affinity in [0, 1], derived from the cached profile.
  double artistAffinityFor(String artist, {String? source}) {
    final profile = _profile;
    if (source == null) {
      return _normalizedAffinity(profile.artistScores[artistKey(artist)] ?? 0.0);
    }
    var score = 0.0;
    var found = false;
    for (final event in _log.events) {
      if (event.source != source || artistKey(event.artist) != artistKey(artist)) {
        continue;
      }
      found = true;
      score += _eventScore(event, _clock()) * _decay(event.lastPlayed, _clock());
    }
    return found ? _normalizedAffinity(_clampDouble(score, -5.0, 5.0)) : 0.5;
  }

  /// Track affinity in [0, 1], derived from the cached profile.
  double trackAffinityFor(String trackId, String source) =>
      _normalizedAffinity(_profile.trackScores[trackKey(trackId, source)] ?? 0.0);

  /// Time-of-day pattern signal in [0, 1]; 0.5 means "no strong pattern".
  double hourAffinity(int hour) => _pattern(_profile.hourCounts, hour, 24, 2.0);

  /// Weekday pattern signal in [0, 1] (0 = Monday); 0.5 is neutral.
  double weekdayAffinity(int weekday) =>
      _pattern(_profile.weekdayCounts, weekday, 7, 2.0);

  static double _pattern(Map<int, double> counts, int key, int buckets, double span) {
    if (counts.isEmpty) return 0.5;
    var mean = 0.0;
    for (final value in counts.values) {
      mean += value;
    }
    mean /= buckets;
    if (mean <= 0) return 0.5;
    final value = counts[key] ?? 0.0;
    return _clampDouble(value / (mean * span), 0.0, 1.0);
  }

  /// Normalized co-listening strength between two track keys in [0, 1].
  double coListeningAffinity(String fromTrackKey, String toTrackKey) {
    final count = _profile.coCounts[fromTrackKey]?[toTrackKey] ?? 0;
    return count / (count + 4.0);
  }

  /// Tracks most often played in the same day/surface as [trackKey].
  List<String> relatedTrackKeys(String trackKey, {int limit = 5}) {
    final edges = _profile.coCounts[trackKey];
    if (edges == null || edges.isEmpty) return <String>[];
    final sorted = edges.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return sorted.take(limit).map((e) => e.key).toList();
  }

  /// 0 = routine listening, 1 = eager to discover. Cached.
  double get discoveryAppetite => _profile.discoveryAppetite;

  /// Explicitly excluded track keys (`source|id`).
  Set<String> get notInterestedTrackIds => Set<String>.unmodifiable(
        _profile.notInterested,
      );

  bool isNotInterested(String trackId, String source) =>
      notInterestedTrackIds.contains(trackKey(trackId, source));

  /// Records explicit negative feedback and refreshes the cache immediately.
  Future<void> markNotInterested(
    Track track, {
    DateTime? at,
    String? surface,
  }) =>
      markNotInterestedById(
        trackId: track.id,
        source: track.source,
        title: track.title,
        artist: track.artist,
        at: at,
        surface: surface ?? 'feedback',
      );

  Future<void> markNotInterestedById({
    required String trackId,
    required String source,
    String title = 'Untitled',
    String artist = 'Unknown artist',
    DateTime? at,
    String surface = 'feedback',
  }) async {
    await _log.recordPlay(
      trackId: trackId,
      source: source,
      title: title,
      artist: artist,
      listenPercent: 0.0,
      completedPlay: false,
      skippedEarly: true,
      notInterested: true,
      surface: surface,
      playedAt: at,
    );
    recompute(force: true);
  }

  /// True if the user explicitly marked this track "not interested".
  /// Implicit early skips also count for seven days (legacy behaviour).
  bool isDisliked(String trackId, String source) {
    if (isNotInterested(trackId, source)) return true;
    final now = _clock();
    for (final event in _log.events) {
      if (event.trackId != trackId || event.source != source) continue;
      if (event.skippedEarly &&
          now.difference(event.lastPlayed).inDays < 7) {
        return true;
      }
    }
    return false;
  }

  /// Returns tracks the user has explicitly liked (completed play >= 80%).
  List<String> get likedTrackIds =>
      List<String>.unmodifiable(_profile.liked.toList());

  /// Returns tracks played in the last 48 hours (for repeat prevention).
  List<String> get recentTrackIds =>
      List<String>.unmodifiable(_profile.recent.toList());

  /// Returns tracks marked as "not interested" or skipped early.
  List<String> get skippedTrackIds {
    final ids = <String>{..._profile.skipped, ..._profile.notInterested};
    return ids.toList();
  }

  DateTime? lastPlayedFor(String trackId, String source) =>
      _profile.lastPlayed[trackKey(trackId, source)];

  bool hasTrackHistory(String trackId, String source) =>
      _profile.trackScores.containsKey(trackKey(trackId, source));

  bool hasArtistHistory(String artist) =>
      _profile.artistScores.containsKey(artistKey(artist));

  /// A candidate is exploratory when neither the track nor the artist has
  /// appeared in the retained history.
  bool isExploratory(Track track) =>
      !hasTrackHistory(track.id, track.source) &&
      !hasArtistHistory(track.artist);
}

class _TasteSnapshot {
  final Map<String, double> artistScores;
  final Map<String, double> trackScores;
  final Map<int, double> hourCounts;
  final Map<int, double> weekdayCounts;
  final Map<String, Map<String, int>> coCounts;
  final Map<String, DateTime> lastPlayed;
  final Map<String, String> artistByTrack;
  final Set<String> notInterested;
  final Set<String> liked;
  final Set<String> skipped;
  final Set<String> recent;
  final double discoveryAppetite;
  final int eventCount;

  const _TasteSnapshot({
    required this.artistScores,
    required this.trackScores,
    required this.hourCounts,
    required this.weekdayCounts,
    required this.coCounts,
    required this.lastPlayed,
    required this.artistByTrack,
    required this.notInterested,
    required this.liked,
    required this.skipped,
    required this.recent,
    required this.discoveryAppetite,
    required this.eventCount,
  });
}

/// Legacy getter for compatibility.
TasteProfile get tasteProfile => TasteProfile.instance;
