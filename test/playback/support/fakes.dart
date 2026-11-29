import 'dart:async';

import 'package:audio_service/audio_service.dart' show MediaItem;
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';

import 'package:kernl/models/track.dart';
import 'package:kernl/services/audio_player_service.dart';
import 'package:kernl/services/extractor_service.dart';
import 'package:kernl/services/reco/queue_curator.dart';

/// Controllable [AudioPlayerLike] with broadcast streams so subscriptions can
/// be rewired when the active player changes during a crossfade.
class FakeAudioPlayer implements AudioPlayerLike {
  FakeAudioPlayer({this.name = 'player'});

  final String name;
  final StreamController<PlayerState> _stateController =
      StreamController<PlayerState>.broadcast();
  final StreamController<PlaybackEvent> _eventController =
      StreamController<PlaybackEvent>.broadcast();
  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  final StreamController<SequenceState?> _sequenceController =
      StreamController<SequenceState?>.broadcast();

  bool _playing = false;
  ProcessingState _processingState = ProcessingState.idle;
  Duration _position = Duration.zero;
  Duration? _duration;
  double _volume = 1;
  double _speed = 1;
  AudioSource? source;
  int _currentIndex = 0;

  final List<String> calls = <String>[];
  final List<double> volumeChanges = <double>[];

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
  double get volume => _volume;

  @override
  double get speed => _speed;

  @override
  Future<void> play() async {
    calls.add('play');
    _playing = true;
    _processingState = ProcessingState.ready;
    _stateController.add(PlayerState(_playing, _processingState));
  }

  @override
  Future<void> pause() async {
    calls.add('pause');
    _playing = false;
    _processingState = ProcessingState.ready;
    _stateController.add(PlayerState(_playing, _processingState));
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
    _playing = false;
    _processingState = ProcessingState.idle;
    _position = Duration.zero;
    _stateController.add(PlayerState(_playing, _processingState));
  }

  @override
  Future<Duration?> setAudioSource(
    AudioSource source, {
    int? initialIndex,
    Duration? initialPosition,
    bool preload = false,
  }) async {
    calls.add('setAudioSource');
    this.source = source;
    _currentIndex = initialIndex ?? 0;
    _duration = _durationOf(source);
    _playing = false;
    _processingState = ProcessingState.loading;
    _stateController.add(PlayerState(_playing, _processingState));
    return _duration;
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    calls.add('seek');
    if (position == null) return;
    _position = position;
    _positionController.add(_position);
  }

  @override
  Future<void> seekToNext() async {
    calls.add('seekToNext');
    _currentIndex++;
    _emitSequenceState();
  }

  @override
  Future<void> seekToPrevious() async => calls.add('seekToPrevious');

  @override
  Future<void> setVolume(double volume) async {
    calls.add('setVolume');
    _volume = volume;
    volumeChanges.add(volume);
  }

  @override
  Future<void> setSpeed(double speed) async {
    calls.add('setSpeed');
    _speed = speed;
  }

  @override
  Future<void> dispose() async {
    await _stateController.close();
    await _eventController.close();
    await _positionController.close();
    await _sequenceController.close();
  }

  void emitPosition(Duration value) {
    _position = value;
    _positionController.add(value);
  }

  void emitState(PlayerState state) {
    _playing = state.playing;
    _processingState = state.processingState;
    _stateController.add(state);
  }

  void _emitSequenceState() {
    final concatenated = source;
    if (concatenated is! ConcatenatingAudioSource) return;
    final sequence =
        concatenated.children.whereType<IndexedAudioSource>().toList();
    if (_currentIndex < 0 || _currentIndex >= sequence.length) return;
    _sequenceController.add(
      SequenceState(
        sequence,
        _currentIndex,
        List<int>.generate(sequence.length, (index) => index),
        false,
        LoopMode.off,
      ),
    );
  }

  double get lastVolume => volumeChanges.isEmpty ? 1 : volumeChanges.last;

  static Duration? _durationOf(AudioSource source) {
    if (source is ConcatenatingAudioSource) {
      for (final child in source.children) {
        final duration = _durationOf(child);
        if (duration != null) return duration;
      }
      return null;
    }
    if (source is IndexedAudioSource) {
      final tag = source.tag;
      return tag is MediaItem ? tag.duration : null;
    }
    return null;
  }
}

/// Extractor with deterministic in-memory URLs. Network paths are overridden
/// so tests never reach a live host.
class FakeExtractor extends ExtractorService {
  FakeExtractor({Map<String, String>? urls})
      : _urls = urls ?? <String, String>{},
        super(client: http.Client());

  final Map<String, String> _urls;
  final Set<String> failingTracks = <String>{};
  final List<Track> resolveCalls = <Track>[];
  int getRelatedCalls = 0;

  String urlFor(Track track) =>
      _urls['${track.source}|${track.id}'] ??
      'https://example.test/${track.source}/${track.id}.m4a';

  @override
  Future<List<StreamCandidate>> resolveStreamUrlCandidates(
    Track track, {
    bool forceRefresh = false,
  }) async {
    if (failingTracks.contains(track.id)) {
      throw StateError('candidate resolution failed for ${track.id}');
    }
    return <StreamCandidate>[StreamCandidate(urlFor(track), 'fake')];
  }

  @override
  Future<String> resolveStreamUrl(Track track,
      {bool forceRefresh = false}) async {
    resolveCalls.add(track);
    if (failingTracks.contains(track.id)) {
      throw StateError('resolution failed for ${track.id}');
    }
    return urlFor(track);
  }

  @override
  Future<void> prefetchStreamUrl(Track track) async {
    resolveCalls.add(track);
  }

  @override
  Future<List<Track>> getRelated(Track track, {int limit = 10}) async {
    getRelatedCalls++;
    throw StateError('autoplay must use QueueCurator, not getRelated');
  }

  @override
  bool isSongTrack(Track track) => true;
}

/// Curator that records the context it was given and returns a fixed segment.
class FakeCurator implements QueueCurator {
  FakeCurator({this.segment});

  CuratedSegment? segment;
  int calls = 0;
  CurationContext? lastContext;

  @override
  Future<CuratedSegment?> curateNext(CurationContext context) async {
    calls++;
    lastContext = context;
    return segment;
  }

  @override
  Future<CuratedSegment?> nextSegment(CurationContext context) =>
      curateNext(context);
}

/// Curator whose result can be delivered after a newer play request.
class GatedCurator implements QueueCurator {
  final Completer<CuratedSegment?> _gate = Completer<CuratedSegment?>();

  int calls = 0;
  CurationContext? lastContext;

  void complete(CuratedSegment? segment) {
    if (!_gate.isCompleted) _gate.complete(segment);
  }

  @override
  Future<CuratedSegment?> curateNext(CurationContext context) async {
    calls++;
    lastContext = context;
    return _gate.future;
  }

  @override
  Future<CuratedSegment?> nextSegment(CurationContext context) =>
      curateNext(context);
}

Track fakeTrack(String id, {Duration? duration}) => Track(
      id: id,
      source: 'youtube',
      title: 'Song $id',
      artist: 'Artist $id',
      duration: duration ?? const Duration(minutes: 3),
    );
