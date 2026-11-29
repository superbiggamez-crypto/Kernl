import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:kernl/services/reco/candidate_source.dart';
import 'package:kernl/services/reco/ranker.dart';

import 'support/reco_harness.dart';

void main() {
  test('score is the weighted sum of all components plus adjustments', () async {
    final h = RecoHarness();
    await h.play(
      'fav-1',
      artist: 'Fav Artist',
      title: 'Fav One',
      ago: const Duration(hours: 20),
      hour: 20,
    );
    await h.play(
      'fav-2',
      artist: 'Fav Artist',
      title: 'Fav Two',
      ago: const Duration(days: 2),
      hour: 20,
    );
    await h.play(
      'skip',
      artist: 'Bad Artist',
      title: 'Bad Song',
      ago: const Duration(days: 3),
      completed: false,
      skippedEarly: true,
      hour: 20,
    );

    final seed = h.track('seed', artist: 'Seed Artist', title: 'Seed Song');
    final candidate = h.candidate(
      'fav-2',
      artist: 'Fav Artist',
      title: 'Fav Two',
    );
    final score = h.ranker.scoreCandidate(
      candidate,
      seed,
      context: h.context,
    );

    final weighted = sum(score.contributions.values);
    expect(closeEnough(score.total, weighted + score.adjustments), lessThan(1e-9));
    for (final entry in score.values.entries) {
      expect(entry.value, inInclusiveRange(0.0, 1.0));
      expect(
        closeEnough(
          score.contributions[entry.key]!,
          entry.value * h.config.weightFor(entry.key),
        ),
        lessThan(1e-9),
        reason: 'weight mismatch for ${entry.key}',
      );
    }

    expect(score.values['artistAffinity']!, greaterThan(0.6));
    expect(score.values['trackAffinity']!, greaterThan(0.5));
    expect(score.values['timeOfDay']!, closeTo(1.0, 1e-9));
    expect(score.values['weekday']!, closeTo(1.0, 1e-9));
    expect(score.penalized48h, isFalse);
  });

  test('profile caches recompute after roughly ten new plays', () async {
    final h = RecoHarness();
    h.taste.recompute(force: true);
    final before = h.taste.recomputeCount;

    for (var i = 0; i < 9; i++) {
      await h.play('fill-$i', artist: 'Filler', ago: const Duration(days: 10));
    }
    expect(h.taste.needsRecompute, isFalse);
    expect(h.taste.recomputeCount, before);

    await h.play('fill-9', artist: 'Filler', ago: const Duration(days: 10));
    expect(h.taste.needsRecompute, isTrue);
    h.taste.ensureFresh();
    expect(h.taste.recomputeCount, before + 1);
  });

  test('why() produces a reason grounded in the score breakdown', () async {
    final h = RecoHarness();
    await h.play(
      'fav',
      artist: 'Fav Artist',
      title: 'Fav Song',
      ago: const Duration(days: 2),
    );
    await h.play(
      'fav-other',
      artist: 'Fav Artist',
      title: 'Another Fav Song',
      ago: const Duration(days: 4),
    );
    final seed = h.track('seed', artist: 'Seed Artist', title: 'Seed Song');
    final candidate = h.candidate('fav', artist: 'Fav Artist', title: 'Fav Song');
    final ranked = h.ranker.rankCandidates(
      <CandidateTrack>[candidate],
      seed,
      context: h.context,
    );

    expect(ranked, isNotEmpty);
    final reason = h.ranker.why('fav');
    expect(reason, startsWith('Because '));
    expect(reason, contains('Fav Artist'));
    expect(h.ranker.lastBreakdown('fav'), isNotNull);
    expect(h.ranker.why('unknown'), contains('fresh pick'));
  });
}
