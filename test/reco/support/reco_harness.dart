import 'dart:math';

import 'package:kernl/models/track.dart';
import 'package:kernl/services/reco/candidate_source.dart';
import 'package:kernl/services/reco/listening_log.dart';
import 'package:kernl/services/reco/ranker.dart';
import 'package:kernl/services/reco/taste_profile.dart';

/// Builds isolated recommendation objects backed by an in-memory event store
/// and a fixed clock. No network, no SharedPreferences, no sqflite plugin.
class RecoHarness {
  RecoHarness({DateTime? now, RecoConfig? config})
      : now = now ?? DateTime(2026, DateTime.january, 15, 20, 0),
        config = config ?? const RecoConfig() {
    log = ListeningLog.withStore(
      InMemoryListeningEventStore(),
      clock: () => this.now,
    );
    taste = TasteProfile(log: log, clock: () => this.now);
    ranker = StreamRanker(taste: taste, config: this.config, clock: () => this.now);
  }

  final DateTime now;
  final RecoConfig config;
  late final ListeningLog log;
  late final TasteProfile taste;
  late final StreamRanker ranker;

  RankContext get context => RankContext(
        now: now,
        hour: now.hour,
        weekday: now.weekday - 1,
      );

  Future<void> play(
    String id, {
    required String artist,
    String title = 'A Song',
    String source = 'youtube',
    Duration ago = Duration.zero,
    bool completed = true,
    bool skippedEarly = false,
    bool notInterested = false,
    int? hour,
  }) {
    final playedAt = now.subtract(ago);
    final timestamp = hour == null
        ? playedAt
        : DateTime(playedAt.year, playedAt.month, playedAt.day, hour);
    return log.recordPlay(
      trackId: id,
      source: source,
      title: title,
      artist: artist,
      listenPercent: completed ? 100.0 : 10.0,
      completedPlay: completed,
      skippedEarly: skippedEarly,
      notInterested: notInterested,
      surface: 'queue',
      playedAt: timestamp,
    );
  }

  Track track(
    String id, {
    required String artist,
    String title = 'A Song',
    String source = 'youtube',
    Duration duration = const Duration(minutes: 3),
  }) =>
      Track(
        id: id,
        source: source,
        title: title,
        artist: artist,
        duration: duration,
      );

  CandidateTrack candidate(
    String id, {
    required String artist,
    String title = 'A Song',
    String source = 'youtube',
    double score = 0.8,
  }) =>
      CandidateTrack(
        track: track(id, artist: artist, title: title, source: source),
        score: score,
        reason: 'test source',
        source: source,
      );
}

/// Fake candidate source used by curator tests to avoid live HTTP calls.
class FakeCandidateSource extends CandidateSource {
  FakeCandidateSource(this.tracks);

  final List<CandidateTrack> tracks;

  @override
  String get name => 'fake';

  @override
  Future<List<CandidateTrack>> candidates({
    required String? seedTrackId,
    required String seedTitle,
    required String seedArtist,
    required String seedSource,
    int limit = 20,
  }) async =>
      tracks.take(limit).toList();
}

double sum(Iterable<double> values) =>
    values.fold<double>(0.0, (total, value) => total + value);

double closeEnough(double a, double b) => (a - b).abs();
