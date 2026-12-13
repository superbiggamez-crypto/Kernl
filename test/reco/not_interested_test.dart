import 'package:flutter_test/flutter_test.dart';
import 'package:kernl/models/track.dart';
import 'package:kernl/services/extractor_service.dart';
import 'package:kernl/services/reco/candidate_source.dart';
import 'package:kernl/services/reco/queue_curator.dart';
import 'package:kernl/services/reco/ranker.dart';
import 'package:kernl/services/reco/taste_profile.dart';

import 'support/reco_harness.dart';

void main() {
  test('not-interested tracks are hard-excluded from ranking and curation',
      () async {
    final h = RecoHarness(
      config: const RecoConfig().copyWith(segmentSize: 3),
    );
    await h.play('blocked', artist: 'Blocked Artist', ago: const Duration(days: 5));
    await h.taste.markNotInterestedById(
      trackId: 'blocked',
      source: 'youtube',
      title: 'Blocked Song',
      artist: 'Blocked Artist',
      at: h.now,
    );

    expect(h.taste.isNotInterested('blocked', 'youtube'), isTrue);
    expect(h.taste.isDisliked('blocked', 'youtube'), isTrue);
    expect(h.taste.notInterestedTrackIds, contains('youtube|blocked'));

    final candidates = <CandidateTrack>[
      h.candidate('blocked', artist: 'Blocked Artist', title: 'Blocked Song'),
      h.candidate('ok', artist: 'Okay Artist', title: 'Okay Song'),
      h.candidate('fresh', artist: 'Fresh Artist', title: 'Fresh Song'),
    ];
    final seed = h.track('seed', artist: 'Seed Artist', title: 'Seed Song');

    final ranked = h.ranker.rankCandidates(
      candidates,
      seed,
      context: h.context,
    );
    expect(ranked.map((c) => c.track.id), isNot(contains('blocked')));
    expect(ranked, isNotEmpty);

    final curator = RuleBasedCurator(
      ExtractorService(),
      config: h.config,
      ranker: h.ranker,
      taste: h.taste,
      sources: <CandidateSource>[FakeCandidateSource(candidates)],
    );
    final segment = await curator.nextSegment(
      CurationContext(
        currentTrack: seed,
        queue: const <Track>[],
        recentHistory: const <Track>[],
        now: h.now,
        timeOfDay: h.now.hour,
        weekday: h.now.weekday - 1,
      ),
    );
    expect(segment, isNotNull);
    expect(
      segment!.tracks.map((t) => TasteProfile.trackKey(t.id, t.source)),
      isNot(contains('youtube|blocked')),
    );
  });

  test('markNotInterested persists through the event log', () async {
    final h = RecoHarness();
    await h.taste.markNotInterested(
      h.track('hated', artist: 'Hated Artist', title: 'Hated Song'),
    );
    final events = h.log.eventsForTrack('hated', 'youtube');
    expect(events.length, 1);
    expect(events.single.notInterested, isTrue);
    expect(events.single.surface, 'feedback');
    expect(h.log.events.first.trackId, 'hated');
  });
}
