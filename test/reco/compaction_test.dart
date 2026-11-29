import 'package:flutter_test/flutter_test.dart';
import 'package:kernl/services/reco/listening_log.dart';

import 'support/reco_harness.dart';

void main() {
  test('compaction removes events older than 12 months and keeps recent ones',
      () async {
    final h = RecoHarness();
    await h.play('ancient', artist: 'Old Artist', ago: const Duration(days: 400));
    await h.play('older', artist: 'Old Artist', ago: const Duration(days: 380));
    await h.play('middle', artist: 'Old Artist', ago: const Duration(days: 200));
    await h.play('recent', artist: 'New Artist', ago: const Duration(days: 10));
    await h.play('today', artist: 'New Artist', ago: const Duration(days: 1));

    expect(h.log.events.length, 5);
    expect(h.log.events.first.trackId, 'today');

    final removed = await h.log.compactOldEvents();
    expect(removed, 2);
    expect(h.log.events.length, 3);
    expect(
      h.log.events.map((e) => e.trackId),
      <String>['today', 'recent', 'middle'],
    );
    expect(
      await h.log.compactOldEvents(),
      0,
      reason: 'compaction is idempotent',
    );
  });

  test('daily and weekly aggregates roll up the retained events', () async {
    final h = RecoHarness();
    await h.play('a', artist: 'Artist A', ago: const Duration(days: 1));
    await h.play('b', artist: 'Artist A', ago: const Duration(days: 1));
    await h.play('c', artist: 'Artist B', ago: const Duration(days: 8));

    final daily = await h.log.dailyAggregates(now: h.now, limit: 10);
    expect(daily.fold<int>(0, (sum, d) => sum + d.plays), 3);
    expect(daily.first.plays, 2);
    expect(daily.first.uniqueTracks, 2);
    expect(daily.first.completedPlays, 2);
    expect(daily.first.topArtists.keys, contains('artist a'));

    final weekly = await h.log.weeklyAggregates(now: h.now, limit: 4);
    expect(weekly.fold<int>(0, (sum, w) => sum + w.plays), 3);
    expect(weekly.first.start.weekday, 1);
  });

  test('aggregate helper is pure and deterministic', () async {
    final h = RecoHarness();
    await h.play('a', artist: 'Artist A', ago: Duration.zero);
    final events = h.log.events;
    final first = aggregateListeningEvents(
      events,
      ListeningAggregatePeriod.day,
      now: h.now,
    );
    final second = aggregateListeningEvents(
      events.reversed.toList(),
      ListeningAggregatePeriod.day,
      now: h.now,
    );
    expect(first.length, 1);
    expect(first.single.plays, 1);
    expect(second.single.toJson(), first.single.toJson());
  });
}
