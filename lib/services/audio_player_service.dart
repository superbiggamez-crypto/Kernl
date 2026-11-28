import 'dart:async';

import 'package:audio_service/audio_service.dart' show MediaItem;
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../models/playback_queue.dart';
import '../models/track.dart';
import 'extractor_service.dart';
import 'history_manager.dart';

/// UI state derived from just_audio's real [PlayerState] stream. No intent
/// flag is ever used to claim that audio is playing.
enum PlaybackUiState { idle, loading, buffering, playing, paused, error }

extension PlaybackUiStateX on PlaybackUiState {
  String get label => switch (this) {
        PlaybackUiState.idle => 'READY',
        PlaybackUiState.loading => 'LOADING',
        PlaybackUiState.buffering => 'BUFFERING',
        PlaybackUiState.playing => 'PLAYING',
        PlaybackUiState.paused => 'PAUSED',
        PlaybackUiState.error => 'ERROR',
      };
}

/// Playback engine built on just_audio.
///
/// * A windowed [ConcatenatingAudioSource] holds the current song and the next
///   few queued songs, so native gapless advance is instant.
/// * Stream URLs are resolved through the cached extractor and prefetched in
///   the background. No whole-file downloads are performed.
/// * Every async play request has a generation/intent token, so rapid taps and
///   explicit pause can never be overridden by stale work.
/// Interface subset of [AudioPlayer] used by [AudioPlayerService].
/// Extracting it lets tests inject a mock player without needing platform
/// channels, while production keeps using the real [AudioPlayer].
abstract class AudioPlayerLike {
  Stream<PlayerState> get playerStateStream;
  Stream<PlaybackEvent> get playbackEventStream;
  Stream<Duration> get positionStream;
  Stream<SequenceState?> get sequenceStateStream;
  bool get playing;
  ProcessingState get processingState;
  Duration get position;
  Duration? get duration;
  double get volume;
  double get speed;
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<Duration?> setAudioSource(
    AudioSource source, {
    int? initialIndex,
    Duration? initialPosition,
    bool preload = false,
  });
  Future<void> seek(Duration? position, {int? index});
  Future<void> seekToNext();
  Future<void> seekToPrevious();
  Future<void> setVolume(double volume);
  Future<void> setSpeed(double speed);
  Future<void> dispose();
}

/// Production adapter: delegates every [_AudioPlayerLike] member to a real
/// [AudioPlayer]. [AudioPlayer] itself is not changed, so this class is the
/// only place that touches just_audio's platform-dependent API.
class _RealAudioPlayer implements AudioPlayerLike {
  final AudioPlayer _delegate = AudioPlayer(
    audioLoadConfiguration: const AudioLoadConfiguration(
      darwinLoadControl: DarwinLoadControl(
        automaticallyWaitsToMinimizeStalling: false,
        preferredForwardBufferDuration: Duration(seconds: 8),
      ),
    ),
  );

  @override
  Stream<PlayerState> get playerStateStream => _delegate.playerStateStream;

  @override
  Stream<PlaybackEvent> get playbackEventStream => _delegate.playbackEventStream;

  @override
  Stream<Duration> get positionStream => _delegate.positionStream;

  @override
  Stream<SequenceState?> get sequenceStateStream => _delegate.sequenceStateStream;

  @override
  bool get playing => _delegate.playing;

  @override
  ProcessingState get processingState => _delegate.processingState;

  @override
  Duration get position => _delegate.position;

  @override
  Duration? get duration => _delegate.duration;

  @override
  double get volume => _delegate.volume;

  @override
  double get speed => _delegate.speed;

  @override
  Future<void> play() => _delegate.play();

  @override
  Future<void> pause() => _delegate.pause();

  @override
  Future<void> stop() => _delegate.stop();

  @override
  Future<Duration?> setAudioSource(
    AudioSource source, {
    int? initialIndex,
    Duration? initialPosition,
    bool preload = false,
  }) =>
      _delegate.setAudioSource(
        source,
        initialIndex: initialIndex,
        initialPosition: initialPosition,
        preload: preload,
      );

  @override
  Future<void> seek(Duration? position, {int? index}) =>
      _delegate.seek(position, index: index);

  @override
  Future<void> seekToNext() => _delegate.seekToNext();

  @override
  Future<void> seekToPrevious() => _delegate.seekToPrevious();

  @override
  Future<void> setVolume(double volume) => _delegate.setVolume(volume);

  @override
  Future<void> setSpeed(double speed) => _delegate.setSpeed(speed);

  @override
  Future<void> dispose() => _delegate.dispose();
}

class AudioPlayerService extends ChangeNotifier {
  AudioPlayerService({
    required this.extractor,
    required this.history,
    required this.session,
    AudioPlayerLike? audioPlayer,
  }) : _player = audioPlayer ?? _RealAudioPlayer() {
    _stateSubscription = _player.playerStateStream.listen(
      _onPlayerState,
      onError: _onPlayerError,
    );
    _eventSubscription = _player.playbackEventStream.listen(
      (_) => _notifyState(),
      onError: _onPlayerError,
    );
    _positionSubscription = _player.positionStream.listen(_onRawPosition);
    _sequenceSubscription =
        _player.sequenceStateStream.listen(_onSequenceState);
    _interruptionSubscription =
        session.interruptionEventStream.listen(_onInterruption);
    _noisySubscription =
        session.becomingNoisyEventStream.listen((_) => unawaited(pause()));
  }

  final ExtractorService extractor;
  final HistoryManager history;
  final AudioSession session;

  final AudioPlayerLike _player;
  final PlaybackQueue _queue = PlaybackQueue();

  Track? _currentTrack;
  ConcatenatingAudioSource? _playlist;
  List<Track> _playlistTracks = <Track>[];
  int _playlistIndex = 0;

  final List<Track> _previousTracks = <Track>[];
  final List<Track> _sessionTracks = <Track>[];

  RepeatMode _repeatMode = RepeatMode.off;
  bool _shuffle = false;

  int _playGeneration = 0;
  int _intentGeneration = 0;
  bool _supposedToBePlaying = false;
  bool _transitioning = false;
  bool _handlingNaturalEnd = false;
  bool _syncingPlaylist = false;
  bool _autoplayLoading = false;
  int _queueRevision = 0;
  bool _currentPlayRecorded = false;
  bool _resumeAfterInterruption = false;

  bool _preparing = false;
  String? _playbackError;
  Timer? _readyTimer;
  Completer<void>? _readyCompleter;
  Timer? _sleepTimer;

  static const String _testStreamUrl =
      'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-1.mp3';

  final StreamController<String> _errorController =
      StreamController<String>.broadcast();
  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  DateTime _lastPositionPublish = DateTime.fromMillisecondsSinceEpoch(0);

  StreamSubscription<PlayerState>? _stateSubscription;
  StreamSubscription<PlaybackEvent>? _eventSubscription;
  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<SequenceState?>? _sequenceSubscription;
  StreamSubscription<AudioInterruptionEvent>? _interruptionSubscription;
  StreamSubscription<void>? _noisySubscription;

  //--------------------------------------------------------------------------
  // State
  //--------------------------------------------------------------------------

  Stream<String> get errorStream => _errorController.stream;
  Stream<Duration> get positionStream => _positionController.stream;
  Stream<PlayerState> get playerStateStream => _player.playerStateStream;

  /// Status shown by every surface. It is computed from real just_audio state.
  PlaybackUiState get uiState {
    if (_playbackError != null) return PlaybackUiState.error;
    if (_preparing) return PlaybackUiState.loading;
    return switch (_player.processingState) {
      ProcessingState.idle => PlaybackUiState.idle,
      ProcessingState.loading => PlaybackUiState.loading,
      ProcessingState.buffering => PlaybackUiState.buffering,
      ProcessingState.ready =>
        _player.playing ? PlaybackUiState.playing : PlaybackUiState.paused,
      ProcessingState.completed => PlaybackUiState.idle,
    };
  }

  String? get playbackError => _playbackError;

  bool get isPlaying => _player.playing;
  double get speed => _player.speed;

  Future<void> setSpeed(double speed) => _player.setSpeed(speed.clamp(0.5, 2.0));

  Track? get currentTrack => _currentTrack;
  List<Track> get queue => _queue.items;
  int get upcomingCount => _queue.length;
  Duration get position => _player.position;

  Duration get duration {
    final actual = _player.duration;
    if (actual != null && actual > Duration.zero) return actual;
    return _currentTrack?.duration ?? Duration.zero;
  }

  ProcessingState get processingState => _player.processingState;
  Track? get nextTrack => _queue.next;
  RepeatMode get repeatMode => _repeatMode;
  bool get shuffleOn => _shuffle;

  bool isCurrent(Track track) =>
      _currentTrack != null &&
      _currentTrack!.id == track.id &&
      _currentTrack!.source == track.source;

  bool isQueued(Track track) => _queue.contains(track);

  /// Whether a play transition is currently in flight. Exposed for tests.
  bool get transitioningInProgress => _transitioning;

  //--------------------------------------------------------------------------
  // Queue
  //--------------------------------------------------------------------------

  Future<void> playNow(Track track, {List<Track>? context}) async {
    // Keep a snapshot so a failed stream resolution cannot destroy the list
    // the user was already listening to.
    final snapshot = _PlaybackSnapshot.capture(
      queue: _queue.items,
      playlistTracks: _playlistTracks,
      playlistIndex: _playlistIndex,
      current: _currentTrack,
    );
    _queue.playNow(track, context ?? _queue.items);
    notifyListeners();
    await _startPlaylist(track, replaceQueue: false, rollback: snapshot);
  }

  void queueAll(List<Track> tracks, {Track? excluding}) {
    _queue.addAllUnique(tracks, excluding: excluding);
    _onQueueChanged();
  }

  void enqueue(Track track, {Track? excluding}) =>
      queueAll(<Track>[track], excluding: excluding);

  void queueNext(Track track, {Track? excluding}) {
    _queue.addNextUnique(track, excluding: excluding);
    _onQueueChanged();
  }

  void removeFromQueue(Track track) {
    _queue.remove(track);
    _onQueueChanged();
  }

  void clearQueue() {
    _queue.clear();
    _onQueueChanged();
  }

  void moveTrackTo(int oldIndex, int newIndex) {
    _queue.move(oldIndex, newIndex);
    _onQueueChanged();
  }

  Future<void> playQueueItemAt(int index) async {
    final track = _queue.playFromHere(index);
    if (track == null) return;
    notifyListeners();
    await _startPlaylist(track, replaceQueue: false);
  }

  void toggleShuffle() {
    _shuffle = !_shuffle;
    if (_shuffle) _queue.shuffleUpcoming();
    _onQueueChanged();
  }

  void cycleRepeat() {
    _repeatMode = switch (_repeatMode) {
      RepeatMode.off => RepeatMode.all,
      RepeatMode.all => RepeatMode.one,
      RepeatMode.one => RepeatMode.off,
    };
    notifyListeners();
  }

  void _onQueueChanged() {
    _queueRevision++;
    notifyListeners();
    if (_currentTrack != null && !_transitioning && _playlist != null) {
      unawaited(_syncQueuedSources());
    }
  }

  //--------------------------------------------------------------------------
  // Playback
  //--------------------------------------------------------------------------

  Future<void> _startPlaylist(
    Track track, {
    bool replaceQueue = true,
    Duration? initialPosition,
    bool shouldPlay = true,
    bool forceRefresh = false,
    String? directUrl,
    _PlaybackSnapshot? rollback,
  }) async {
    final generation = ++_playGeneration;
    final intent = ++_intentGeneration;

    _transitioning = true;
    _currentPlayRecorded = false;
    _supposedToBePlaying = shouldPlay;
    _playbackError = null;
    _setPreparing(true);

    if (replaceQueue) {
      _queue.playNow(track, _queue.items);
    }
    _pushPrevious(_currentTrack);
    _rememberSessionTrack(track);
    _currentTrack = track;
    _playlistIndex = 0;
    _playlistTracks = <Track>[track];
    notifyListeners();

    List<StreamCandidate> candidates;
    try {
      candidates = directUrl != null
          ? <StreamCandidate>[StreamCandidate(directUrl, 'direct')]
          : await _resolveForPlay(
              track,
              generation,
              intent,
              forceRefresh: forceRefresh,
            );
    } catch (e, st) {
      _logError('RESOLVE', e, st);
      if (_stillValid(generation, intent)) {
        final restored = rollback != null;
        if (rollback != null) {
          _queue.replaceWith(rollback.queue);
          _currentTrack = rollback.current;
          _playlistTracks = List<Track>.from(rollback.playlistTracks);
          _playlistIndex = rollback.playlistIndex;
          notifyListeners();
        }
        _transitioning = false;
        _setPreparing(false);
        if (restored && _player.playing) {
          // Keep the honest "playing" state for the song that never stopped.
          _emitError(
            '"${track.displayTitle}" could not be loaded. '
            'Previous song kept playing.',
          );
          notifyListeners();
        } else {
          _fail('"${track.displayTitle}" could not be loaded. Tap retry.', e, st);
        }
      } else {
        _releaseStaleTransition(generation, intent);
      }
      return;
    }
    if (!_stillValid(generation, intent)) {
      _releaseStaleTransition(generation, intent);
      return;
    }

    await _installPlaylistWithCandidates(
      track: track,
      candidates: candidates,
      generation: generation,
      intent: intent,
      initialPosition: initialPosition,
      shouldPlay: shouldPlay,
    );
  }

  Future<List<StreamCandidate>> _resolveForPlay(
    Track track,
    int generation,
    int intent, {
    bool forceRefresh = false,
  }) async {
    try {
      return await extractor.resolveStreamUrlCandidates(
        track,
        forceRefresh: forceRefresh,
      );
    } catch (e, st) {
      _logError('RESOLVE_FIRST', e, st);
      if (!_stillValid(generation, intent)) rethrow;
      // Only retry on an expired/forbidden URL (403). A timeout or other error
      // means the instance is dead; retrying the same URL just burns the budget
      // again. Surface the error immediately instead.
      final message = e.toString();
      final isExpiredOrForbidden = message.contains('403') ||
          message.contains('expired') ||
          message.contains('signature');
      if (!isExpiredOrForbidden) rethrow;
      extractor.invalidateStreamUrl(track);
      return extractor.resolveStreamUrlCandidates(
        track,
        forceRefresh: true,
      );
    }
  }

  /// Waits up to [_kReadyTimeout] for just_audio to reach ProcessingState.ready.
  /// Returns true if ready was observed, false on timeout.
  static const Duration _kReadyTimeout = Duration(seconds: 6);

  Future<bool> _waitForReady(int generation, int intent) async {
    _readyCompleter = Completer<void>();
    final timer = Timer(_kReadyTimeout, () {
      if (!_readyCompleter!.isCompleted) {
        _readyCompleter!.completeError(
          TimeoutException('ready timeout', _kReadyTimeout),
        );
      }
    });
    try {
      await _readyCompleter!.future;
      timer.cancel();
      return true;
    } catch (_) {
      timer.cancel();
      return false;
    } finally {
      _readyCompleter = null;
    }
  }

  Future<void> _installPlaylistWithCandidates({
    required Track track,
    required List<StreamCandidate> candidates,
    required int generation,
    required int intent,
    Duration? initialPosition,
    required bool shouldPlay,
  }) async {
    for (var i = 0; i < candidates.length; i++) {
      final candidate = candidates[i];
      final isLast = i == candidates.length - 1;

      try {
        await _installSingleCandidate(
          track: track,
          candidate: candidate,
          generation: generation,
          intent: intent,
          initialPosition: initialPosition,
          shouldPlay: shouldPlay,
        );
        // Candidate succeeded — URL is now cached and playing.
        return;
      } catch (e, st) {
        // Mark this URL as bad so it's not reused this session.
        extractor.invalidateStreamUrl(track);
        _logError('CANDIDATE_FAIL ${candidate.resolver}', e, st);
        if (isLast) {
          _transitioning = false;
          _setPreparing(false);
          _supposedToBePlaying = false;
          _fail(
            '"${track.displayTitle}" could not be loaded. Tap retry.',
            e,
            st,
          );
        }
        // Otherwise continue to the next candidate.
      }
    }
  }

  /// Installs a single candidate URL and waits up to 6s for `ready`.
  /// Throws if the candidate fails, so the caller can try the next one.
  Future<void> _installSingleCandidate({
    required Track track,
    required StreamCandidate candidate,
    required int generation,
    required int intent,
    Duration? initialPosition,
    required bool shouldPlay,
  }) async {
    _playlistTracks = <Track>[track];
    final playlist = ConcatenatingAudioSource(children: [
      _source(track, candidate.url),
    ]);
    _playlist = playlist;
    _playlistIndex = 0;

    unawaited(_debugInspectUrl(track, candidate.url));

    await _player.stop();
    if (!_stillValid(generation, intent)) return;

    await _player.setAudioSource(playlist, initialIndex: 0, preload: false);
    if (!_stillValid(generation, intent)) return;

    _startReadyWatchdog(generation, intent);

    if (initialPosition != null && initialPosition > Duration.zero) {
      await _player.seek(initialPosition);
      if (!_stillValid(generation, intent)) return;
    }

    await session.setActive(true);
    await _player.setVolume(1);
    await _player.setSpeed(1);
    if (!shouldPlay) {
      _transitioning = false;
      _supposedToBePlaying = false;
      _setPreparing(false);
      notifyListeners();
      return;
    }

    // Never await AudioPlayer.play(): in just_audio 0.9.x the returned Future
    // does not complete until the song pauses, stops or completes.
    unawaited(
      _player.play().catchError((e, st) {
        _logError('PLAY', e, st);
        if (!_stillValid(generation, intent)) return;
        _transitioning = false;
        _setPreparing(false);
        _supposedToBePlaying = false;
        _fail('Could not start "${track.displayTitle}". Tap retry.', e, st);
      }),
    );
    _transitioning = false;
    _supposedToBePlaying = true;
    // Keep _preparing = true until _onPlayerState observes
    // ProcessingState.ready, so the loading symbol shows while buffering.
    notifyListeners();

    // Wait up to 6s for just_audio to reach `ready`. If it doesn't, throw so
    // the caller can try the next candidate.
    final ready = await _waitForReady(generation, intent);
    if (!ready) {
      throw TimeoutException(
        'Candidate ${candidate.resolver} did not reach ready in 6s',
        _kReadyTimeout,
      );
    }

    _setPreparing(false);
    if (shouldPlay) unawaited(_prefetchMore());
  }

  Future<void> playNext() async {
    final generation = _playGeneration;
    final intent = _intentGeneration;

    if (_playlist != null && _playlistIndex + 1 < _playlistTracks.length) {
      if (_stillValid(generation, intent)) await _player.seekToNext();
      return;
    }

    Track? next = _queue.takeNext();
    if (next == null &&
        _repeatMode == RepeatMode.all &&
        _sessionTracks.length > 1) {
      final current = _currentTrack;
      _queue.replaceWith(
        _sessionTracks
            .where((track) => !isCurrent(track) && track != current)
            .toList(),
      );
      next = _queue.takeNext();
    }

    if (next == null && _currentTrack != null) {
      // Never make the end of a song wait on network discovery. Candidates are
      // warmed while playback is still running; if they are late, stop now.
      unawaited(_ensureAutoplayCandidates());
    }

    if (!_stillValid(generation, intent)) return;
    if (next == null) {
      await stop();
      return;
    }
    await _startPlaylist(next, replaceQueue: false);
  }

  Future<void> playPrevious() async {
    if (position > const Duration(seconds: 3)) {
      await seekTo(Duration.zero);
      return;
    }

    await _recordCurrentPlay(completedPlay: false);
    if (_playlist != null && _playlistIndex > 0) {
      await _player.seekToPrevious();
      return;
    }

    if (_previousTracks.isNotEmpty) {
      final previous = _previousTracks.removeLast();
      await _startPlaylist(previous, replaceQueue: false);
      return;
    }
    await seekTo(Duration.zero);
  }

  Future<void> togglePlayPause() async {
    if (_player.playing) {
      await pause();
      return;
    }
    await resume();
  }

  /// Starts or resumes playback without ever turning an active play command
  /// into a pause. Used by system media controls and video hand-off.
  Future<void> resume() async {
    if (_player.playing) return;
    final track = _currentTrack;
    if (track == null) return;

    if (_playbackError != null) {
      await retry();
      return;
    }

    if (_playlist == null || _player.processingState == ProcessingState.idle) {
      await _startPlaylist(track, replaceQueue: false);
      return;
    }

    final intent = ++_intentGeneration;
    _supposedToBePlaying = true;
    try {
      await session.setActive(true);
      if (intent != _intentGeneration || !_supposedToBePlaying) return;
      unawaited(
        _player.play().catchError((e, st) {
          _logError('RESUME_PLAY', e, st);
          if (intent != _intentGeneration) return;
          _supposedToBePlaying = false;
          _transitioning = false;
          _setPreparing(false);
          _fail('Could not resume playback. Tap retry.', e, st);
        }),
      );
      _transitioning = false;
      _setPreparing(false);
      if (intent == _intentGeneration) notifyListeners();
    } catch (e, st) {
      _logError('RESUME', e, st);
      if (intent == _intentGeneration) {
        _supposedToBePlaying = false;
        _transitioning = false;
        _setPreparing(false);
        _fail('Could not resume playback. Tap retry.', e, st);
      }
    }
  }

  /// Re-resolves the current track and retries through the same player path.
  Future<void> retry() async {
    final track = _currentTrack;
    if (track == null) return;
    _playbackError = null;
    await _startPlaylist(track, replaceQueue: false, forceRefresh: true);
  }

  /// Debug-only: a known-good HTTPS MP3 pushed through the exact same player
  /// path as real songs. If this plays but songs don't, the extractor is at
  /// fault; if this fails, the audio session/player setup is at fault.
  Future<void> playTestStream() async {
    const track = Track(
      id: 'debug-test-stream',
      source: 'test',
      title: 'Debug test stream',
      artist: 'Kernl',
      duration: Duration.zero,
    );
    await _startPlaylist(track, replaceQueue: false, directUrl: _testStreamUrl);
  }

  /// Explicit resume used when the video player closes. Unlike toggle, this
  /// can never accidentally pause the song again.
  Future<void> resumeFromVideo() async {
    if (_currentTrack != null && !_player.playing) await resume();
  }

  Future<void> pause() async {
    _intentGeneration++;
    _supposedToBePlaying = false;
    _resumeAfterInterruption = false;
    await _player.pause();
    notifyListeners();
  }

  /// Starts a sleep timer that fades out playback over 10 seconds and then stops.
  /// Passing Duration.zero cancels any existing sleep timer.
  Future<void> startSleepTimer(Duration duration) async {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (duration <= Duration.zero) return;
    _sleepTimer = Timer(duration, () async {
      _sleepTimer = null;
      // Fade out over 10 seconds, then stop.
      final steps = 20;
      final stepDuration = Duration(seconds: 10) ~/ steps;
      final startVolume = _player.volume;
      for (int i = 1; i <= steps; i++) {
        await Future.delayed(stepDuration);
        await _player.setVolume(startVolume * (1.0 - i / steps));
      }
      await _player.setVolume(0);
      await stop();
    });
  }

  /// Cancels any active sleep timer.
  Future<void> cancelSleepTimer() async {
    _sleepTimer?.cancel();
    _sleepTimer = null;
  }

  Future<void> stop() async {
    _intentGeneration++;
    _supposedToBePlaying = false;
    _resumeAfterInterruption = false;
    _readyTimer?.cancel();
    _readyTimer = null;
    await _player.stop();
    await session.setActive(false);
    notifyListeners();
  }

  Future<void> skipCurrent() async {
    if (_repeatMode == RepeatMode.one) {
      await seekTo(Duration.zero);
      return;
    }
    // Persist history without keeping an explicit skip behind storage I/O.
    unawaited(_recordCurrentPlay(completedPlay: false));
    await playNext();
  }

  Future<void> seekTo(Duration position) async {
    final total = duration;
    final target = total > Duration.zero && position > total ? total : position;
    if (target < Duration.zero) return;
    await _player.seek(target);
    _publishPosition(target, force: true);
    notifyListeners();
  }

  //--------------------------------------------------------------------------
  // Stream events
  //--------------------------------------------------------------------------

  void _onRawPosition(Duration position) => _publishPosition(position);

  void _publishPosition(Duration position, {bool force = false}) {
    if (_positionController.isClosed) return;
    final now = DateTime.now();
    if (!force &&
        position != Duration.zero &&
        now.difference(_lastPositionPublish) <
            const Duration(milliseconds: 200)) {
      return;
    }
    _lastPositionPublish = now;
    _positionController.add(position);
  }

  /// Simulates a just_audio player state change. For tests only.
  void pumpPlayerState(PlayerState state) => _onPlayerState(state);

  void _onPlayerState(PlayerState state) {
    if (state.processingState == ProcessingState.ready) {
      _readyTimer?.cancel();
      _readyTimer = null;
      if (_preparing) _setPreparing(false);
      _readyCompleter?.complete();
      _readyCompleter = null;
    }
    notifyListeners();
    if (state.processingState == ProcessingState.completed) {
      unawaited(_handleNaturalEnd());
    }
  }

  void _onPlayerError(Object error, StackTrace stackTrace) {
    String detail = '';
    if (error is PlayerException) {
      detail = ' (code ${error.code}: ${error.message ?? 'unknown'})';
    }
    _logError('PLAYER_ERROR$detail', error, stackTrace);
    if (_transitioning || _playbackError != null) return;
    final track = _currentTrack;
    _fail(
      '${track == null ? 'Playback' : '"${track.displayTitle}"'} '
      'failed$detail. Tap retry.',
      error,
      stackTrace,
    );
  }

  void _notifyState() => notifyListeners();

  Future<void> _handleNaturalEnd() async {
    if (_transitioning || _handlingNaturalEnd) return;
    _handlingNaturalEnd = true;
    try {
      // Writing history must not add a gap before the next song starts.
      unawaited(_recordCurrentPlay(completedPlay: true));
      if (_repeatMode == RepeatMode.one && _currentTrack != null) {
        await seekTo(Duration.zero);
        if (_supposedToBePlaying) {
          await session.setActive(true);
          unawaited(
            _player.play().catchError((e, st) {
              _logError('REPEAT_PLAY', e, st);
              _supposedToBePlaying = false;
              _transitioning = false;
              _setPreparing(false);
              _fail('Could not repeat track. Tap retry.', e, st);
            }),
          );
        }
        return;
      }
      await playNext();
    } finally {
      _handlingNaturalEnd = false;
    }
  }

  void _onSequenceState(SequenceState? state) {
    final index = state?.currentIndex ?? 0;
    if (index < 0 ||
        index >= _playlistTracks.length ||
        index == _playlistIndex ||
        _transitioning) {
      return;
    }

    final previous = _currentTrack;
    if (previous != null) {
      final naturalAdvance = index > _playlistIndex;
      unawaited(_recordPlay(
        previous,
        completedPlay: naturalAdvance,
        percentOverride: naturalAdvance ? 100.0 : null,
      ));
    }
    final nextTrack = _playlistTracks[index];
    // The queue contains every upcoming track, including sources already
    // preloaded into the native playlist. Remove only the track that just
    // became current; removing [index] items here used to drop later songs
    // after a natural advance.
    _queue.remove(nextTrack);
    _queueRevision++;
    _pushPrevious(previous);
    _playlistIndex = index;
    _currentTrack = nextTrack;
    _currentPlayRecorded = false;
    notifyListeners();
    unawaited(_prefetchMore());
  }

  /// Warms related songs while the current song is still playing so a one-song
  /// queue does not freeze at the end waiting on a search request.
  Future<void> _ensureAutoplayCandidates() async {
    final track = _currentTrack;
    if (_autoplayLoading || track == null || !_queue.isEmpty) return;
    _autoplayLoading = true;
    final generation = _playGeneration;
    final intent = _intentGeneration;
    try {
      final related = await extractor
          .getRelated(track, limit: 8)
          .timeout(const Duration(seconds: 6));
      if (!_stillValid(generation, intent) || !_queue.isEmpty) return;
      final songs = related.where(extractor.isSongTrack).toList();
      if (songs.isEmpty) return;
      _queue.addAllUnique(songs, excluding: track);
      _onQueueChanged();
    } catch (e, st) {
      _logError('AUTOPLAY', e, st);
    } finally {
      _autoplayLoading = false;
    }
  }

  Future<void> _prefetchMore() async {
    if (_queue.isEmpty) unawaited(_ensureAutoplayCandidates());
    final next = _queue.items.take(3).toList();
    // Warm extra URLs independently. One slow provider response must not hold
    // back the nearest next track from being added to the native playlist.
    for (final track in next) {
      unawaited(extractor.prefetchStreamUrl(track));
    }
    await _syncQueuedSources();
  }

  /// Updates only sources after the active item. Queue edits must never stop
  /// or seek the song already playing.
  Future<void> _syncQueuedSources() async {
    final playlist = _playlist;
    final generation = _playGeneration;
    final intent = _intentGeneration;
    final revision = _queueRevision;
    final currentIndex = _playlistIndex;
    if (playlist == null ||
        _syncingPlaylist ||
        _transitioning ||
        !_stillValid(generation, intent)) {
      return;
    }
    _syncingPlaylist = true;

    try {
      final candidates = _queue.items.take(2).toList();
      final resolved = <_ResolvedTrack>[];
      for (final track in candidates) {
        try {
          final url = await extractor.resolveStreamUrl(track);
          if (!_stillValid(generation, intent) ||
              _playlist != playlist ||
              revision != _queueRevision ||
              currentIndex != _playlistIndex) {
            return;
          }
          resolved.add(_ResolvedTrack(track, url));
        } catch (e, st) {
          _logError('SYNC_QUEUE ${track.id}', e, st);
        }
      }
      if (!_stillValid(generation, intent) ||
          _playlist != playlist ||
          revision != _queueRevision ||
          currentIndex != _playlistIndex) {
        return;
      }
      final desired = resolved.map((item) => item.track).toList();
      final existing = _playlistTracks.skip(currentIndex + 1).toList();
      if (desired.length == existing.length) {
        var unchanged = true;
        for (var i = 0; i < desired.length; i++) {
          if (desired[i] != existing[i]) {
            unchanged = false;
            break;
          }
        }
        if (unchanged) return;
      }

      while (_playlistTracks.length > _playlistIndex + 1) {
        await playlist.removeAt(_playlistTracks.length - 1);
        _playlistTracks.removeLast();
      }
      for (final item in resolved) {
        await playlist.add(_source(item.track, item.url));
        _playlistTracks.add(item.track);
      }
    } finally {
      _syncingPlaylist = false;
      if (_playlist == playlist &&
          _stillValid(generation, intent) &&
          (revision != _queueRevision || currentIndex != _playlistIndex)) {
        unawaited(Future<void>.microtask(_syncQueuedSources));
      }
    }
  }

  void _onInterruption(AudioInterruptionEvent event) {
    if (event.begin) {
      _resumeAfterInterruption = _supposedToBePlaying && _player.playing;
      return;
    }
    if (!_resumeAfterInterruption) return;
    _resumeAfterInterruption = false;
    if (_supposedToBePlaying && !_player.playing && _currentTrack != null) {
      unawaited(resumeFromVideo());
    }
  }

  //--------------------------------------------------------------------------
  // Helpers
  //--------------------------------------------------------------------------

  // Plain AudioSource.uri: custom headers force just_audio's local proxy on
  // iOS. Invidious local URLs and SoundCloud CDN URLs are public HTTPS, so no
  // headers are needed and AVPlayer reads the stream directly.
  AudioSource _source(Track track, String url) => AudioSource.uri(
        Uri.parse(url),
        tag: MediaItem(
          id: '${track.source}|${track.id}',
          title: track.displayTitle,
          artist: track.displayArtist,
          album: 'Kernl',
          artUri: Uri.tryParse(track.artworkUrl ?? ''),
          duration: track.duration > Duration.zero ? track.duration : null,
        ),
      );

  void _pushPrevious(Track? track) {
    if (track == null) return;
    final last = _previousTracks.isEmpty ? null : _previousTracks.last;
    if (last != null && last == track) return;
    _previousTracks.add(track);
    if (_previousTracks.length > 50) _previousTracks.removeAt(0);
  }

  void _rememberSessionTrack(Track track) {
    if (_sessionTracks.contains(track)) return;
    _sessionTracks.add(track);
    if (_sessionTracks.length > 100) _sessionTracks.removeAt(0);
  }

  Future<void> _recordCurrentPlay({required bool completedPlay}) async {
    final track = _currentTrack;
    if (track != null) await _recordPlay(track, completedPlay: completedPlay);
  }

  Future<void> _recordPlay(
    Track track, {
    required bool completedPlay,
    double? percentOverride,
  }) async {
    if (_currentPlayRecorded) return;
    _currentPlayRecorded = true;
    final total = duration.inMilliseconds;
    final played = position.inMilliseconds;
    final percent = percentOverride ??
        (total > 0 ? (played / total) * 100 : (completedPlay ? 100.0 : 0.0));
    await history.recordPlay(
      trackId: track.id,
      title: track.displayTitle,
      artist: track.displayArtist,
      source: track.source,
      listenPercent: percent.clamp(0.0, 100.0),
      completedPlay: completedPlay,
      artworkUrl: track.artworkUrl,
      durationSeconds: track.duration.inSeconds,
    );
  }

  bool _stillValid(int generation, int intent) =>
      generation == _playGeneration && intent == _intentGeneration;

  /// A pause while a track is loading only changes the intent. Release the
  /// transition lock so the paused player can respond to the next command.
  void _releaseStaleTransition(int generation, int intent) {
    if (generation == _playGeneration && intent != _intentGeneration) {
      _transitioning = false;
    }
  }

  void _setPreparing(bool value) {
    if (_preparing == value) return;
    _preparing = value;
    notifyListeners();
  }

  void _startReadyWatchdog(int generation, int intent) {
    _readyTimer?.cancel();
    _readyTimer = Timer(const Duration(seconds: 10), () {
      if (!_stillValid(generation, intent)) return;
      if (_player.processingState == ProcessingState.ready) return;
      _fail(
        'Audio did not become ready within 10 seconds. Tap retry.',
        TimeoutException('ready timeout', const Duration(seconds: 10)),
        StackTrace.current,
      );
    });
  }

  void _logError(String where, Object error, StackTrace? stackTrace) {
    if (!kDebugMode) return;
    debugPrint('KERNL_$where: $error\n$stackTrace');
  }

  void _fail(String message, Object error, StackTrace? stackTrace) {
    _logError('FAIL $message', error, stackTrace);
    _readyTimer?.cancel();
    _readyTimer = null;
    _preparing = false;
    _transitioning = false;
    _supposedToBePlaying = false;
    final changed = _playbackError != message;
    _playbackError = message;
    if (changed) _emitError(message);
    notifyListeners();
  }

  String _safeUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    return uri.replace(queryParameters: const <String, String>{}).toString();
  }

  Future<void> _debugInspectUrl(Track track, String url) async {
    if (!kDebugMode) return;
    debugPrint('KERNL_STREAM final (${track.source}): ${_safeUrl(url)}');
    if (Uri.parse(url).scheme != 'https') {
      debugPrint('KERNL_STREAM blocked by ATS (non-HTTPS): ${_safeUrl(url)}');
    }
    // The bounded range probe lives in ExtractorService.verifyStreamUrl. Do
    // not duplicate it here: an http.get would buffer the whole song.
  }

  void _emitError(String message) {
    if (!_errorController.isClosed) _errorController.add(message);
  }

  @override
  Future<void> dispose() async {
    _playGeneration++;
    _intentGeneration++;
    _supposedToBePlaying = false;
    _readyTimer?.cancel();
    await _stateSubscription?.cancel();
    await _eventSubscription?.cancel();
    await _positionSubscription?.cancel();
    await _sequenceSubscription?.cancel();
    await _interruptionSubscription?.cancel();
    await _noisySubscription?.cancel();
    await _positionController.close();
    await _errorController.close();
    await _player.dispose();
    super.dispose();
  }
}

class _ResolvedTrack {
  final Track track;
  final String url;
  const _ResolvedTrack(this.track, this.url);
}

/// State captured before a play request mutates the visible queue, so a
/// failed resolution can put the previous queue and current song back.
class _PlaybackSnapshot {
  final List<Track> queue;
  final List<Track> playlistTracks;
  final int playlistIndex;
  final Track? current;

  const _PlaybackSnapshot({
    required this.queue,
    required this.playlistTracks,
    required this.playlistIndex,
    required this.current,
  });

  factory _PlaybackSnapshot.capture({
    required List<Track> queue,
    required List<Track> playlistTracks,
    required int playlistIndex,
    required Track? current,
  }) {
    return _PlaybackSnapshot(
      queue: List<Track>.from(queue),
      playlistTracks: List<Track>.from(playlistTracks),
      playlistIndex: playlistIndex,
      current: current,
    );
  }
}
