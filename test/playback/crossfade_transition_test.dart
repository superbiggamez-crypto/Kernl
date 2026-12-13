import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kernl/models/track.dart';
import 'package:kernl/services/audio_player_service.dart';
import 'package:kernl/services/dj/transition_engine.dart'
    show DjTransitionCurve, DjTransitionType;
import 'package:kernl/services/history_manager.dart';
import 'package:kernl/services/reco/listening_log.dart';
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
  late FakeAudioPlayer outgoing;
  late FakeAudioPlayer incoming;
  late AudioPlayerService service;
  late Track a;
  late Track b;

  Future<void> build({double crossfadeSeconds = 0.4}) async {
    extractor = FakeExtractor();
    outgoing = FakeAudioPlayer(name: 'outgoing');
    incoming = FakeAudioPlayer(name: 'incoming');
    a = fakeTrack('a', duration: const Duration(minutes: 1));
    b = fakeTrack('b', duration: const Duration(minutes: 1));
    service = AudioPlayerService(
      extractor: extractor,
      history: HistoryManager.instance,
      session: session,
      audioPlayer: outgoing,
      incomingAudioPlayer: incoming,
      curator: FakeCurator(),
      listeningLog: ListeningLog.withStore(InMemoryListeningEventStore()),
    );
    service.queueAll(<Track>[b]);
    await service.playNow(a, context: <Track>[a, b]);
    if (crossfadeSeconds > 0) {
      service.setCrossfade(crossfadeSeconds, DjTransitionType.crossfade);
    }
  }

  /// Emits the near-end position without asserting a fade started.
  Future<void> emitNearEnd() async {
    outgoing.emitPosition(const Duration(seconds: 41));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    outgoing.emitPosition(const Duration(seconds: 59, milliseconds: 700));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  /// Mirrors real playback: the URL is warmed at ~20s left, then the fade
  /// starts at `crossfadeSeconds` left.
  Future<void> armTransition() async {
    await emitNearEnd();
    expect(service.transitioningInProgress, isTrue,
        reason: 'crossfade should start near the end of the outgoing track');
  }

  tearDown(() async {
    await service.dispose();
    extractor.dispose();
  });

  test('equal-power ramp switches metadata at 50% and swaps active player',
      () async {
    await build();
    await armTransition();

    expect(incoming.calls, contains('play'));
    expect(service.currentTrack, a);

    service.pumpTransitionProgress(0.25);
    final quarter =
        DjTransitionCurve.volumes(type: DjTransitionType.crossfade, progress: .25);
    expect(outgoing.lastVolume, closeTo(quarter.outgoing, 0.0001));
    expect(incoming.lastVolume, closeTo(quarter.incoming, 0.0001));
    expect(service.currentTrack, a);

    service.pumpTransitionProgress(0.5);
    expect(service.currentTrack, b);

    service.pumpTransitionProgress(1.0);
    expect(service.transitioningInProgress, isFalse);
    expect(incoming.lastVolume, 1.0);
    expect(outgoing.lastVolume, 0.0);
    expect(service.isPlaying, isTrue, reason: 'active player is now incoming');
    expect(service.currentTrack, b);
  });

  test('pause freezes both players and resume continues the ramp', () async {
    await build(crossfadeSeconds: 2);
    await armTransition();
    service.pumpTransitionProgress(0.25);

    await service.pause();
    expect(outgoing.playing, isFalse);
    expect(incoming.playing, isFalse);
    expect(service.transitioningInProgress, isTrue);

    await service.resume();
    expect(outgoing.playing, isTrue);
    expect(incoming.playing, isTrue);
    expect(service.transitioningInProgress, isTrue);

    service.pumpTransitionProgress(1.0);
    expect(service.currentTrack, b);
    expect(service.isPlaying, isTrue);
  });

  test('seek before 50% keeps the outgoing track and restores the queue',
      () async {
    await build();
    await armTransition();
    service.pumpTransitionProgress(0.25);

    await service.seekTo(const Duration(seconds: 5));

    expect(service.transitioningInProgress, isFalse);
    expect(service.currentTrack, a);
    expect(outgoing.position, const Duration(seconds: 5));
    expect(outgoing.lastVolume, 1.0);
    expect(incoming.lastVolume, 0.0);
    expect(service.queue, contains(b));
  });

  test('seek after 50% keeps the incoming track as the active player',
      () async {
    await build();
    await armTransition();
    service.pumpTransitionProgress(0.6);

    await service.seekTo(const Duration(seconds: 12));

    expect(service.transitioningInProgress, isFalse);
    expect(service.currentTrack, b);
    expect(incoming.position, const Duration(seconds: 12));
    expect(incoming.lastVolume, 1.0);
    expect(outgoing.lastVolume, 0.0);
    expect(service.isPlaying, isTrue);
  });

  test('failed incoming load keeps the current song playing', () async {
    await build();
    extractor.failingTracks.add(b.id);

    outgoing.emitPosition(const Duration(seconds: 59, milliseconds: 700));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(service.transitioningInProgress, isFalse);
    expect(service.currentTrack, a);
    expect(outgoing.playing, isTrue);
    expect(service.playbackError, isNull);
    expect(service.queue, contains(b));
  });

  test('repeat-one bypasses the crossfade', () async {
    await build();
    service.cycleRepeat(); // off -> all
    service.cycleRepeat(); // all -> one

    await emitNearEnd();

    expect(service.transitioningInProgress, isFalse);
    expect(incoming.calls, isNot(contains('play')));
    expect(service.currentTrack, a);
  });

  test('without DJ configured the original single-player path is unchanged',
      () async {
    await build(crossfadeSeconds: 0);

    outgoing.emitPosition(const Duration(seconds: 59, milliseconds: 700));
    await Future<void>.delayed(Duration.zero);

    expect(service.transitioningInProgress, isFalse);
    expect(incoming.calls, isEmpty);
    expect(service.currentTrack, a);

    outgoing.emitState(PlayerState(false, ProcessingState.completed));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(service.currentTrack, b);
    expect(incoming.calls, isEmpty);
  });
}
