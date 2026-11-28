import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';

import 'package:kernl/models/playback_queue.dart';
import 'package:kernl/models/track.dart';
import 'package:kernl/services/audio_player_service.dart';
import 'package:kernl/services/extractor_service.dart';
import 'package:kernl/services/history_manager.dart';

class FakeExtractor extends ExtractorService {
  FakeExtractor() : super(client: http.Client());

  @override
  Future<String> resolveStreamUrl(Track track,
      {bool forceRefresh = false}) async {
    return 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-1.mp3';
  }
}

/// Mock just_audio player: streams are controllable, methods are no-ops.
/// Implements [_AudioPlayerLike] without touching platform channels.
class MockAudioPlayer implements AudioPlayerLike {
  final _stateController = StreamController<PlayerState>();
  final _eventController = StreamController<PlaybackEvent>();
  final _positionController = StreamController<Duration>();
  final _sequenceController = StreamController<SequenceState?>();

  bool _playing = false;
  ProcessingState _processingState = ProcessingState.idle;
  Duration _position = Duration.zero;
  Duration? _duration;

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
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setSpeed(double speed) async {}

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
  late AudioPlayerService player;
  late FakeExtractor extractor;
  late MockAudioPlayer mockPlayer;
  late AudioSession session;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    session = await AudioSession.instance;
  });

  setUp(() {
    extractor = FakeExtractor();
    mockPlayer = MockAudioPlayer();
    final history = HistoryManager.instance;
    player = AudioPlayerService(
      extractor: extractor,
      history: history,
      session: session,
      audioPlayer: mockPlayer,
    );
  });

  tearDown(() async {
    await player.dispose();
    await mockPlayer.dispose();
    extractor.dispose();
  });

  test('playNow: transitioning becomes false while audio keeps playing', () async {
    final track = _track('a');
    expect(player.transitioningInProgress, isFalse);
    expect(player.isPlaying, isFalse);

    await player.playNow(track);

    // play() is fired unauthenticated: transitioning must clear immediately,
    // while the player moves to playing.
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

    // Simulate just_audio reporting completion of the current song.
    mockPlayer.emitState(PlayerState(false, ProcessingState.completed));

    // Natural end handling is async; let it advance.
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

    // First natural end should repeat the same track (seek + play).
    mockPlayer.emitState(PlayerState(false, ProcessingState.completed));
    await Future.delayed(Duration.zero);
    await Future.delayed(Duration.zero);
    expect(player.currentTrack, a);

    // Second natural end should repeat again (still one song in queue).
    mockPlayer.emitState(PlayerState(false, ProcessingState.completed));
    await Future.delayed(Duration.zero);
    await Future.delayed(Duration.zero);
    expect(player.currentTrack, a);
  });
}
