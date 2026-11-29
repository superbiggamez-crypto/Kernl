import 'package:flutter_test/flutter_test.dart';
import 'package:kernl/services/reco/candidate_source.dart';
import 'package:kernl/services/reco/ranker.dart';

import 'support/reco_harness.dart';

void main() {
  test('ranker never returns more than two tracks by the same artist', () async {
    final h = RecoHarness(
      config: const RecoConfig().copyWith(explorationShare: 0.0),
    );
    await h.play('known', artist: 'Known Artist', ago: const Duration(days: 10));

    final candidates = <CandidateTrack>[
      for (var i = 0; i < 5; i++)
        h.candidate('same-$i', artist: 'Same Artist', title: 'Same $i'),
      for (var i = 0; i < 3; i++)
        h.candidate('other-$i', artist: 'Other Artist', title: 'Other $i'),
      h.candidate('third', artist: 'Third Artist', title: 'Third'),
      h.candidate('fourth', artist: 'Fourth Artist', title: 'Fourth'),
    ];

    final ranked = h.ranker.rankCandidates(
      candidates,
      h.track('seed', artist: 'Seed Artist', title: 'Seed'),
      context: h.context,
    );

    final counts = <String, int>{};
    for (final candidate in ranked) {
      final artist = recoArtistKey(candidate.track.artist);
      counts[artist] = (counts[artist] ?? 0) + 1;
    }
    expect(counts['same artist'], 2);
    expect(counts.values.every((count) => count <= 2), isTrue);
    expect(ranked.length, 6);
  });

  test('artist cap is configurable', () async {
    final h = RecoHarness(
      config: const RecoConfig().copyWith(
        explorationShare: 0.0,
        maxPerArtist: 1,
      ),
    );
    final candidates = <CandidateTrack>[
      for (var i = 0; i < 4; i++)
        h.candidate('same-$i', artist: 'Same Artist', title: 'Same $i'),
      h.candidate('other', artist: 'Other Artist', title: 'Other'),
    ];
    final ranked = h.ranker.rankCandidates(
      candidates,
      h.track('seed', artist: 'Seed Artist', title: 'Seed'),
      context: h.context,
    );
    expect(
      ranked.where((c) => recoArtistKey(c.track.artist) == 'same artist').length,
      1,
    );
  });
}
