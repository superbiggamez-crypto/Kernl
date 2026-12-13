import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kernl/models/track.dart';
import 'package:kernl/services/audio_player_service.dart';
import 'package:kernl/services/history_manager.dart';
import 'package:kernl/services/reco/queue_curator.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AudioSession session;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    session = await AudioSession.instance;
    await HistoryManager.instance.clearHistory();
  });

  late FakeExtractor extractor;
  late FakeAudioPlayer player;
  late AudioPlayerService service;

  AudioPlayerService build(QueueCurator curator) {
    extractor = FakeExtractor();
    player = FakeAudioPlayer();
    return AudioPlayerService(
      extractor: extractor,
      history: HistoryManager.instance,
      session: session,
      audioPlayer: player,
      curator: curator,
    );
  }

  tearDown(() async {
    await service.dispose();
    extractor.dispose();
  });

  test('autoplay calls QueueCurator with a CurationContext, not getRelated',
      () async {
    final current = fakeTrack('a');
    final suggested = fakeTrack('b');
    final curator = FakeCurator(
      segment: CuratedSegment(tracks: <Track>[suggested]),
    );
    service = build(curator);

    await service.playNow(current, context: <Track>[current]);
    await service.ensureAutoplayCandidates();

    expect(curator.calls, greaterThanOrEqualTo(1));
    final context = curator.lastContext!;
    expect(context.currentTrack, current);
    expect(context.queue, isEmpty);
    expect(context.recentHistory, isA<List<Track>>());
    expect(context.timeOfDay, DateTime.now().hour);
    expect(context.weekday, DateTime.now().weekday - 1);
    expect(service.queue, <Track>[suggested]);
    expect(extractor.getRelatedCalls, 0);
  });

  test('late curator result is ignored after a newer play request', () async {
    final current = fakeTrack('a');
    final replacement = fakeTrack('replacement');
    final stale = fakeTrack('stale');
    final curator = GatedCurator();
    service = build(curator);

    await service.playNow(current, context: <Track>[current, replacement]);
    service.clearQueue();
    unawaited(service.ensureAutoplayCandidates());
    await Future<void>.delayed(Duration.zero);

    await service.playNow(replacement, context: <Track>[replacement]);
    expect(curator.calls, 1);
    curator.complete(CuratedSegment(tracks: <Track>[stale]));
    await Future<void>.delayed(Duration.zero);

    expect(curator.lastContext!.currentTrack, current);
    expect(service.queue, isEmpty);
    expect(service.currentTrack, replacement);
  });
}
