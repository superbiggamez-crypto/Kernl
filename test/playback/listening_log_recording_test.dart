import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kernl/models/track.dart';
import 'package:kernl/services/audio_player_service.dart';
import 'package:kernl/services/history_manager.dart';
import 'package:kernl/services/reco/listening_log.dart';
import 'package:kernl/services/reco/queue_curator.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AudioSession session;
  late FakeExtractor extractor;
  late FakeAudioPlayer player;
  late ListeningLog log;
  late AudioPlayerService service;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    session = await AudioSession.instance;
    await HistoryManager.instance.clearHistory();
  });

  setUp(() async {
    extractor = FakeExtractor();
    player = FakeAudioPlayer();
    log = ListeningLog.withStore(InMemoryListeningEventStore());
    service = AudioPlayerService(
      extractor: extractor,
      history: HistoryManager.instance,
      session: session,
      audioPlayer: player,
      curator: FakeCurator(),
      listeningLog: log,
    );
  });

  tearDown(() async {
    await service.dispose();
    extractor.dispose();
  });

  Future<void> playThenSkip(Track track) async {
    await service.playNow(track, context: <Track>[track]);
    player.emitPosition(const Duration(seconds: 10));
    await service.skipCurrent();
    // Storage writes are intentionally fire-and-forget.
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  test('skip writes a surface-aware event to ListeningLog and HistoryManager',
      () async {
    final track = fakeTrack('a');
    service.setPlaybackSurface('home');

    await playThenSkip(track);

    expect(log.events, hasLength(1));
    final event = log.events.single;
    expect(event.trackId, track.id);
    expect(event.source, track.source);
    expect(event.title, track.displayTitle);
    expect(event.artist, track.displayArtist);
    expect(event.surface, 'home');
    expect(event.completedPlay, isFalse);
    expect(event.skippedEarly, isTrue);
    expect(event.replayed, isFalse);
    expect(event.listenPercent, greaterThan(0));

    final historyEntry = await HistoryManager.instance.entryFor(
      track.id,
      source: track.source,
    );
    expect(historyEntry, isNotNull);
  });

  test('a replay within the same session is marked replayed', () async {
    final track = fakeTrack('b');

    await playThenSkip(track);
    await playThenSkip(track);

    expect(log.events, hasLength(2));
    expect(log.events.first.replayed, isTrue);
    expect(log.events.last.replayed, isFalse);
  });

  test('a completed natural play is logged once as completed', () async {
    final track = fakeTrack('c');
    service.setPlaybackSurface('queue');
    await service.playNow(track, context: <Track>[track]);

    player.emitState(PlayerState(false, ProcessingState.completed));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(log.events, hasLength(1));
    expect(log.events.single.completedPlay, isTrue);
    expect(log.events.single.surface, 'queue');
    expect(log.events.single.skippedEarly, isFalse);
  });
}
