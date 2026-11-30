import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart';

import 'package:kernl/models/playback_queue.dart';
import 'package:kernl/models/track.dart';
import 'package:kernl/services/audio_player_service.dart'
    show AudioPlayerLike, AudioPlayerService;
import 'package:kernl/services/extractor_service.dart'
    show
        BusyRetryStatus,
        BusyServersException,
        ExtractorService,
        StreamCandidate;
import 'package:kernl/services/history_manager.dart';

class FakeExtractor extends ExtractorService {
  FakeExtractor() : super(client: http.Client());

  @override
  Future<List<StreamCandidate>> resolveStreamUrlCandidates(
    Track track, {
    bool forceRefresh = false,
  }) async {
    return <StreamCandidate>[
      StreamCandidate(
        'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-1.mp3',
        'fake',
      ),
    ];
  }
}

/// Mock just_audio player: streams are controllable, methods are no-ops.
/// Implements [AudioPlayerLike] without touching platform channels.
class MockAudioPlayer implements AudioPlayerLike {
  final _stateController = StreamController<PlayerState>();
  final _eventController = StreamController<PlaybackEvent>();
  final _positionController = StreamController<Duration>();
  final _sequenceController = StreamController<SequenceState?>();

  bool _playing = false;
  ProcessingState _processingState = ProcessingState.idle;
  Duration _position = Duration.zero;
  Duration? _duration;
  double _volume = 1.0;

  @override
  Stream<PlayerState> get playerStateStream => _stateController.stream;

  @override
  Stream<PlaybackEvent> get playbackEventStream => _eventController.stream;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<SequenceState?> get sequenceStateStream => _sequenceController.stream;

  @override
  bool get playing => _playing;

  @override
  ProcessingState get processingState => _processingState;

  @override
  Duration get position => _position;

  @override
  Duration? get duration => _duration;

  @override
  double get speed => 1.0;

  @override
  double get volume => _volume;

  @override
  Future<void> setSpeed(double speed) async {}

  @override
  Future<void> play() async {
    _playing = true;
    _processingState = ProcessingState.ready;
    _stateController.add(PlayerState(_playing, _processingState));
  }

  @override
  Future<void> pause() async {
    _playing = false;
    _processingState = ProcessingState.ready;
    _stateController.add(PlayerState(_playing, _processingState));
  }

  @override
  Future<void> stop() async {
    _playing = false;
    _processingState = ProcessingState.idle;
    _stateController.add(PlayerState(_playing, _processingState));
  }

  @override
  Future<Duration?> setAudioSource(
    AudioSource source, {
    int? initialIndex,
    Duration? initialPosition,
    bool preload = false,
  }) async {
    return null;
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    if (position != null) {
      _position = position;
      _positionController.add(_position);
    }
  }

  @override
  Future<void> seekToNext() async {}

  @override
  Future<void> seekToPrevious() async {}

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume;
  }

  @override
  Future<void> dispose() async {
    await _stateController.close();
    await _eventController.close();
    await _positionController.close();
    await _sequenceController.close();
  }

  void emitState(PlayerState state) {
    _playing = state.playing;
    _processingState = state.processingState;
    _stateController.add(state);
  }
}

Track _track(String id, {String source = 'youtube'}) => Track(
      id: id,
      source: source,
      title: 'Song $id',
      artist: 'Artist $id',
      duration: const Duration(minutes: 3),
    );

void main() {
  group('proxy-only resolver (public API)', () {
    late ExtractorService extractor;
    late MockClient mockClient;

    setUp(() {
      mockClient = MockClient((request) async {
        // Every proxy tier fails; no live network is used.
        return http.Response('error', 500);
      });
      extractor = ExtractorService(
        client: mockClient,
        firstBusyRetryDelay: const Duration(milliseconds: 1),
        secondBusyRetryDelay: const Duration(milliseconds: 2),
        candidateResolveBudget: const Duration(milliseconds: 20),
      );
    });

    tearDown(() {
      extractor.dispose();
      mockClient.close();
    });

    Track ytTrack(String id) => Track(
          id: id,
          source: 'youtube',
          title: 'Song $id',
          artist: 'Artist',
          duration: const Duration(minutes: 3),
        );

    test('legacy direct fallback flag cannot re-enable direct YouTube',
        () async {
      // ignore: deprecated_member_use
      extractor.directYouTubeFallback = true;
      // ignore: deprecated_member_use
      expect(extractor.directYouTubeFallback, isFalse);

      await expectLater(
        extractor.resolveStreamUrlCandidates(ytTrack('test789')),
        throwsA(isA<BusyServersException>()),
      );
    });

    test('no direct resolver is invoked when all tiers fail', () async {
      await expectLater(
        extractor.resolveStreamUrlCandidates(ytTrack('test456')),
        throwsA(isA<BusyServersException>()),
      );
      expect(
        extractor.lastBusyRetryStatus?.message,
        BusyRetryStatus.busyMessage,
      );
    });
  });

  late AudioPlayerService player;
  late FakeExtractor fakeExtractor;
  late MockAudioPlayer mockPlayer;
  late AudioSession session;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    session = await AudioSession.instance;
  });

  setUp(() {
    fakeExtractor = FakeExtractor();
    mockPlayer = MockAudioPlayer();
    final history = HistoryManager.instance;
    player = AudioPlayerService(
      extractor: fakeExtractor,
      history: history,
      session: session,
      audioPlayer: mockPlayer,
    );
  });

  tearDown(() async {
    await player.dispose();
    await mockPlayer.dispose();
    fakeExtractor.dispose();
  });

  test('playNow: transitioning becomes false while audio keeps playing',
      () async {
    final track = _track('a');
    expect(player.transitioningInProgress, isFalse);
    expect(player.isPlaying, isFalse);

    await player.playNow(track);

    expect(player.transitioningInProgress, isFalse);
    expect(player.isPlaying, isTrue);
    expect(player.currentTrack, track);
  });

  test('natural end advances to the next queued track', () async {
    final a = _track('a');
    final b = _track('b');
    final c = _track('c');

    player.queueAll([a, b, c]);
    await player.playNow(a);
    expect(player.currentTrack, a);

    mockPlayer.emitState(PlayerState(false, ProcessingState.completed));

    await Future.delayed(Duration.zero);
    await Future.delayed(Duration.zero);

    expect(player.currentTrack, b);
  });

  test('repeat-one repeats more than once', () async {
    final a = _track('a');
    player.queueAll([a]);
    player.cycleRepeat(); // off -> all
    player.cycleRepeat(); // all -> one

    await player.playNow(a);
    expect(player.repeatMode, RepeatMode.one);

    mockPlayer.emitState(PlayerState(false, ProcessingState.completed));
    await Future.delayed(Duration.zero);
    await Future.delayed(Duration.zero);
    expect(player.currentTrack, a);

    mockPlayer.emitState(PlayerState(false, ProcessingState.completed));
    await Future.delayed(Duration.zero);
    await Future.delayed(Duration.zero);
    expect(player.currentTrack, a);
  });

  test('cancelling during sleep fade prevents later volume changes', () async {
    await player.playNow(_track('sleep'));
    await player.startSleepTimer(const Duration(milliseconds: 10));
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(mockPlayer.volume, lessThan(1.0));
    await player.cancelSleepTimer();

    await Future<void>.delayed(const Duration(milliseconds: 600));

    expect(mockPlayer.volume, 1.0);
    expect(mockPlayer.playing, isTrue);
  });

  test('stopping cancels a pending sleep timer before later playback',
      () async {
    await player.playNow(_track('before-stop'));
    await player.startSleepTimer(const Duration(milliseconds: 10));
    await player.stop();
    await player.playNow(_track('after-stop'));

    await Future<void>.delayed(const Duration(milliseconds: 600));

    expect(mockPlayer.volume, 1.0);
    expect(mockPlayer.playing, isTrue);
  });
}
