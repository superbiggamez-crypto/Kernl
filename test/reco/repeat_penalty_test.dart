import 'package:flutter_test/flutter_test.dart';
import 'package:kernl/services/reco/ranker.dart';

import 'support/reco_harness.dart';

void main() {
  test('tracks replayed within 48 hours receive an explicit penalty', () async {
    final config = const RecoConfig().copyWith(
      artistAffinityWeight: 0.0,
      trackAffinityWeight: 0.0,
      coListeningWeight: 0.0,
      timeOfDayWeight: 0.0,
      weekdayWeight: 0.0,
      discoveryAppetiteWeight: 0.0,
      recencyWeight: 0.0,
      noveltyWeight: 0.0,
      seedTitleWeight: 0.0,
      seedArtistWeight: 0.0,
      durationWeight: 0.0,
      sourceConfidenceWeight: 0.0,
    );
    final recent = RecoHarness(config: config);
    await recent.play(
      'repeat',
      artist: 'Artist',
      title: 'Repeat Song',
      ago: const Duration(hours: 2),
    );
    final old = RecoHarness(config: config);
    await old.play(
      'repeat',
      artist: 'Artist',
      title: 'Repeat Song',
      ago: const Duration(hours: 72),
    );

    final seed = recent.track('seed', artist: 'Seed Artist', title: 'Seed');
    final candidate = recent.candidate('repeat', artist: 'Artist', title: 'Repeat Song');

    final recentScore = recent.ranker.scoreCandidate(
      candidate,
      seed,
      context: recent.context,
    );
    final oldScore = old.ranker.scoreCandidate(
      candidate,
      seed,
      context: old.context,
    );

    expect(recentScore.penalized48h, isTrue);
    expect(oldScore.penalized48h, isFalse);
    expect(
      oldScore.total - recentScore.total,
      closeTo(config.repeatPenalty48h, 1e-9),
    );
    expect(
      recentScore.adjustments,
      closeTo(oldScore.adjustments - config.repeatPenalty48h, 1e-9),
    );
    expect(recentScore.total, lessThan(oldScore.total));
  });

  test('penalty boundary is strictly inside the 48-hour window', () async {
    final config = const RecoConfig().copyWith(
      artistAffinityWeight: 0.0,
      trackAffinityWeight: 0.0,
      coListeningWeight: 0.0,
      timeOfDayWeight: 0.0,
      weekdayWeight: 0.0,
      discoveryAppetiteWeight: 0.0,
      recencyWeight: 0.0,
      noveltyWeight: 0.0,
      seedTitleWeight: 0.0,
      seedArtistWeight: 0.0,
      durationWeight: 0.0,
      sourceConfidenceWeight: 0.0,
    );
    final h = RecoHarness(config: config);
    await h.play(
      'repeat',
      artist: 'Artist',
      title: 'Repeat Song',
      ago: const Duration(hours: 49),
    );
    final score = h.ranker.scoreCandidate(
      h.candidate('repeat', artist: 'Artist', title: 'Repeat Song'),
      h.track('seed', artist: 'Seed Artist', title: 'Seed'),
      context: h.context,
    );
    expect(score.penalized48h, isFalse);
  });
}
