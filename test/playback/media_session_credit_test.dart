import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kernl/models/track.dart';
import 'package:kernl/services/audio_player_service.dart';
import 'package:kernl/services/history_manager.dart';
import 'package:kernl/services/media_session_service.dart';
import 'package:kernl/services/reco/queue_curator.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AudioSession session;
  late FakeExtractor extractor;
  late FakeAudioPlayer player;
  late AudioPlayerService service;
  late KernlAudioHandler handler;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    session = await AudioSession.instance;
  });

  setUp(() async {
    extractor = FakeExtractor();
    player = FakeAudioPlayer();
    service = AudioPlayerService(
      extractor: extractor,
      history: HistoryManager.instance,
      session: session,
      audioPlayer: player,
      curator: FakeCurator(),
    );
    handler = KernlAudioHandler(
      player: service,
      extractor: extractor,
      history: HistoryManager.instance,
    );
  });

  tearDown(() async {
    await handler.close();
    await service.dispose();
    extractor.dispose();
  });

  test('DJ credit is appended only when enabled and keeps real metadata',
      () async {
    final track = fakeTrack('credit');
    expect(handler.djCreditEnabled, isFalse);

    final plain = handler.toMediaItem(track);
    expect(plain.title, track.displayTitle);
    expect(plain.artist, track.displayArtist);

    handler.setDjCredit(true);
    final credited = handler.toMediaItem(track);
    expect(credited.title, '${track.displayTitle} · Kernl DJ');
    expect(credited.artist, '${track.displayArtist} · Kernl DJ');
    expect(credited.id, KernlAudioHandler.mediaId(track));

    handler.setDjCredit(false);
    final restored = handler.toMediaItem(track);
    expect(restored.title, track.displayTitle);
    expect(restored.artist, track.displayArtist);
  });

  test('media item sync uses the credited metadata', () async {
    final track = fakeTrack('now-playing');
    await service.playNow(track, context: <Track>[track]);
    handler.setDjCredit(true);

    final emitted = handler.mediaItem.value;
    expect(emitted, isNotNull);
    expect(emitted!.artist, contains('Kernl DJ'));
    expect(emitted.title, contains(track.displayTitle));
  });
}
