import 'package:flutter_test/flutter_test.dart';
import 'package:kernl/models/track.dart';
import 'package:kernl/services/extractor_service.dart';
import 'package:kernl/services/reco/candidate_source.dart';
import 'package:kernl/services/reco/queue_curator.dart';
import 'package:kernl/services/reco/ranker.dart';

import 'support/reco_harness.dart';

void main() {
  test('ranker fills the configured exploration share', () async {
    final h = RecoHarness(
      config: const RecoConfig().copyWith(explorationShare: 0.5),
    );
    await _seedFamiliar(h);

    final candidates = _candidates(h);
    final ranked = h.ranker.rankCandidates(
      candidates,
      h.track('seed', artist: 'Seed Artist', title: 'Seed Song'),
      context: h.context,
    );

    final exploratory =
        ranked.where((c) => h.ranker.isExploratory(c)).length;
    expect(ranked.length, 8);
    expect(exploratory, greaterThanOrEqualTo(4));
  });

  test('curator enforces exploration share, artist cap and real reasons',
      () async {
    final h = RecoHarness(
      config: const RecoConfig().copyWith(
        explorationShare: 0.5,
        segmentSize: 4,
        maxPerArtist: 2,
      ),
    );
    await _seedFamiliar(h);
    final candidates = _candidates(h);
    final curator = RuleBasedCurator(
      ExtractorService(),
      config: h.config,
      ranker: h.ranker,
      taste: h.taste,
      sources: <CandidateSource>[FakeCandidateSource(candidates)],
    );

    final segment = await curator.nextSegment(
      CurationContext(
        currentTrack: h.track('seed', artist: 'Seed Artist', title: 'Seed Song'),
        queue: const <Track>[],
        recentHistory: const <Track>[],
        now: h.now,
        timeOfDay: h.now.hour,
        weekday: h.now.weekday - 1,
      ),
    );

    expect(segment, isNotNull);
    expect(segment!.tracks.length, 4);
    final exploratoryTracks = segment.tracks
        .where((t) => h.taste.isExploratory(t))
        .length;
    expect(exploratoryTracks, greaterThanOrEqualTo(2));

    final artistCounts = <String, int>{};
    for (final track in segment.tracks) {
      final artist = recoArtistKey(track.artist);
      artistCounts[artist] = (artistCounts[artist] ?? 0) + 1;
    }
    expect(artistCounts.values.every((count) => count <= 2), isTrue);

    expect(segment.introText, startsWith('Why this? '));
    expect(segment.reasons.length, 4);
    expect(
      segment.reasons.values.every(
        (reason) => reason.startsWith('Because ') || reason.contains('pick'),
      ),
      isTrue,
    );
    expect(segment.metadata['explorationShare'], 0.5);
  });
}

Future<void> _seedFamiliar(RecoHarness h) async {
  for (var i = 0; i < 4; i++) {
    await h.play(
      'familiar-$i',
      artist: 'Familiar Artist $i',
      title: 'Familiar $i',
      ago: const Duration(days: 5),
    );
  }
}

List<CandidateTrack> _candidates(RecoHarness h) => <CandidateTrack>[
      for (var i = 0; i < 4; i++)
        h.candidate('familiar-$i', artist: 'Familiar Artist $i', title: 'Familiar $i'),
      for (var i = 0; i < 4; i++)
        h.candidate('fresh-$i', artist: 'Fresh Artist $i', title: 'Fresh $i'),
    ];
