import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart' show MediaItem;
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../models/playback_queue.dart';
import '../models/track.dart';
import 'dj/transition_engine.dart' show DjTransitionCurve, DjTransitionType;
import 'download_service.dart';
import 'extractor_service.dart';
import 'history_manager.dart';
import 'reco/listening_log.dart' show ListeningLog;
import 'reco/queue_curator.dart'
    show CurationContext, CuratedSegment, QueueCurator, RuleBasedCurator;

/// Exposed so callers of [AudioPlayerService.setCrossfade] can name a style
/// without importing the engine directly.
export 'dj/transition_engine.dart' show DjTransitionType;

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
        // Start immediately instead of waiting for a full buffer (iOS default
        // is true, which adds 500ms–2s of pre-buffer before first sound).
        automaticallyWaitsToMinimizeStalling: false,
        // Small forward buffer: start fast, accept occasional re-buffer on weak
        // networks. iOS may not honor this exactly (known just_audio #877), but
        // it signals the intent.
        preferredForwardBufferDuration: Duration(seconds: 2),
        // Cap at 128kbps AAC-LC — iOS hardware-decodes AAC natively, and a
        // lower bitrate fetches the first chunk sooner.
        preferredPeakBitRate: 128000,
      ),
    ),
  );

  @override
  Stream<PlayerState> get playerStateStream => _delegate.playerStateStream;

  @override
  Stream<PlaybackEvent> get playbackEventStream =>
      _delegate.playbackEventStream;

  @override
  Stream<Duration> get positionStream => _delegate.positionStream;

  @override
  Stream<SequenceState?> get sequenceStateStream =>
      _delegate.sequenceStateStream;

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
    AudioPlayerLike? incomingAudioPlayer,
    QueueCurator? curator,
    ListeningLog? listeningLog,
  })  : _playerA = audioPlayer ?? _RealAudioPlayer(),
        _incomingOverride = incomingAudioPlayer,
        _curatorOverride = curator,
        _listeningLog = listeningLog ?? ListeningLog.instance {
    _bindActivePlayerSubscriptions();
    _interruptionSubscription =
        session.interruptionEventStream.listen(_onInterruption);
    _noisySubscription =
        session.becomingNoisyEventStream.listen((_) => unawaited(pause()));
  }

  final ExtractorService extractor;
  final HistoryManager history;
  final AudioSession session;
  final ListeningLog _listeningLog;

  /// The primary player. Normal playback only ever touches this player; the
  /// second player is created lazily the first time a DJ transition is armed.
  final AudioPlayerLike _playerA;
  final AudioPlayerLike? _incomingOverride;
  AudioPlayerLike? _playerB;
  int _activeSlot = 0;

  AudioPlayerLike get _player => _activeSlot == 0 ? _playerA : _playerB!;

  AudioPlayerLike get _inactivePlayer => _activeSlot == 0
      ? (_playerB ??= _incomingOverride ?? _RealAudioPlayer())
      : _playerA;

  AudioPlayerLike _playerAt(int slot) =>
      slot == _activeSlot ? _player : _inactivePlayer;

  void _bindActivePlayerSubscriptions() {
    _stateSubscription?.cancel();
    _eventSubscription?.cancel();
    _positionSubscription?.cancel();
    _sequenceSubscription?.cancel();
    final active = _player;
    _stateSubscription = active.playerStateStream.listen(
      _onPlayerState,
      onError: _onPlayerError,
    );
    _eventSubscription = active.playbackEventStream.listen(
      (_) => _notifyState(),
      onError: _onPlayerError,
    );
    _positionSubscription = active.positionStream.listen(_onRawPosition);
    _sequenceSubscription = active.sequenceStateStream.listen(_onSequenceState);
  }

  final QueueCurator? _curatorOverride;
  QueueCurator? _resolvedCurator;
  QueueCurator get _curator =>
      _resolvedCurator ??= _curatorOverride ?? RuleBasedCurator(extractor);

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
  bool _currentReplayed = false;
  bool _resumeAfterInterruption = false;
  final Set<String> _startedTrackKeys = <String>{};

  /// DJ crossfade is opt-in: with zero seconds the original single-player path
  /// runs unchanged, with no second player and no per-position work.
  double _crossfadeSeconds = 0;
  DjTransitionType _transitionStyle = DjTransitionType.crossfade;

  /// One-shot override requested by the DJ for the next track change. It is
  /// consumed when the transition starts so later manual skips keep the user's
  /// configured style.
  DjTransitionType? _nextTransitionOverride;
  double? _nextTransitionSeconds;
  DjTransitionType _djTransitionType = DjTransitionType.crossfade;
  String _playbackSurface = 'player';

  Timer? _djRampTimer;
  DateTime? _djRampStartedAt;
  Duration _djRampElapsed = Duration.zero;
  Duration _djDuration = Duration.zero;
  double _djRampProgress = 0;
  int _djOutgoingSlot = 0;
  int _djIncomingSlot = 1;
  int _djGeneration = 0;
  int _djIntent = 0;
  bool _djMetadataSwitched = false;
  bool _djPausedDuringTransition = false;
  Track? _djIncomingTrack;
  String? _djIncomingUrl;
  ConcatenatingAudioSource? _djIncomingPlaylist;

  static const Duration _kDjPreloadLead = Duration(seconds: 30);
  static const Duration _kDjRampTick = Duration(milliseconds: 40);
  Track? _preloadedTrack;
  String? _preloadedUrl;
  bool _preloadInFlight = false;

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

  Future<void> setSpeed(double speed) =>
      _player.setSpeed(speed.clamp(0.5, 2.0));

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

  /// The track that will actually play next. When a native playlist is active
  /// this is its upcoming child, not just the logical queue head: autoplay can
  /// append candidates after the playlist was synced, and notification text
  /// must never name a different song than the one AVPlayer starts.
  Track? get nextTrack => _upcomingTrack();
  RepeatMode get repeatMode => _repeatMode;
  bool get shuffleOn => _shuffle;

  bool isCurrent(Track track) =>
      _currentTrack != null &&
      _currentTrack!.id == track.id &&
      _currentTrack!.source == track.source;

  bool isQueued(Track track) => _queue.contains(track);

  /// Whether a play transition is currently in flight. Exposed for tests.
  bool get transitioningInProgress => _transitioning;

  double get crossfadeSeconds => _crossfadeSeconds;
  DjTransitionType get transitionStyle => _transitionStyle;
  DjTransitionType get _activeTransitionType =>
      _nextTransitionOverride ?? _transitionStyle;
  double get _activeCrossfadeSeconds =>
      _nextTransitionSeconds ?? _crossfadeSeconds;
  /// Enablement is based on the configured style, not a one-shot override.
  /// Fixed-length styles (quick blend, fade out/in, talk over) work even when
  /// the crossfade slider is zero.
  bool get djTransitionsEnabled =>
      _durationFor(_transitionStyle, _crossfadeSeconds) > Duration.zero;

  /// Surface written to [ListeningLog] with the next completed play/skip.
  /// Home and discovery surfaces can set this before starting playback.
  String get playbackSurface => _playbackSurface;

  void setPlaybackSurface(String surface) {
    final next = surface.trim();
    if (next.isEmpty) return;
    _playbackSurface = next;
  }

  /// One-shot transition requested by the AI DJ for the next track change.
  /// Manual playback and later DJ picks return to the configured style.
  void requestDjTransition(DjTransitionType type, {double? seconds}) {
    _nextTransitionOverride = type;
    _nextTransitionSeconds = seconds != null && seconds.isFinite && seconds > 0
        ? seconds.clamp(0.0, 30.0)
        : null;
    notifyListeners();
  }

  void _consumeDjTransitionOverride() {
    _nextTransitionOverride = null;
    _nextTransitionSeconds = null;
  }

  /// Configures A/B transitions. `seconds <= 0` (or [DjTransitionType.cut])
  /// restores the original, immediate single-player behaviour.
  void setCrossfade(double seconds, DjTransitionType style) {
    final safe =
        seconds.isFinite && seconds > 0 ? seconds.clamp(0.0, 30.0) : 0.0;
    final wasEnabled = djTransitionsEnabled;
    final changed = safe != _crossfadeSeconds || style != _transitionStyle;
    // A settings tick must not eat a DJ transition that is waiting for the
    // next track change.
    _crossfadeSeconds = safe;
    _transitionStyle = style;
    if (wasEnabled && !djTransitionsEnabled && _transitioning) {
      unawaited(_settleDjTransition(keepIncoming: _djMetadataSwitched));
    }
    if (changed) {
      _preloadedTrack = null;
      _preloadedUrl = null;
    }
    notifyListeners();
  }

  /// Applies a temporary volume multiplier (used by DJ voice ducking) to the
  /// audible player without disturbing speed or playback state.
  Future<void> setVolume(double volume) =>
      _player.setVolume(volume.clamp(0.0, 1.0));

  /// Home/autoplay entry point: asks the curator for a song while the current
  /// track is still playing. Safe to call repeatedly.
  Future<void> ensureAutoplayCandidates() => _ensureAutoplayCandidates();

  /// Test hook: applies a normalized transition ramp without waiting for the
  /// real timer. Mirrors [DjTransitionCurve] progress used in production.
  void pumpTransitionProgress(double progress) {
    if (!_transitioning || _djIncomingTrack == null) return;
    _applyDjRamp(progress, generation: _djGeneration, intent: _djIntent);
  }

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
    // A new explicit play request wins over any in-flight crossfade.
    if (_transitioning) {
      await _settleDjTransition(keepIncoming: _djMetadataSwitched);
    }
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
    _currentReplayed = !_startedTrackKeys.add(_trackKey(track));
    _rememberSessionTrack(track);
    _currentTrack = track;
    _playlistIndex = 0;
    _playlistTracks = <Track>[track];
    notifyListeners();

    final localPath = await DownloadService.instance.localPathFor(track);
    final localUrl = localPath != null && File(localPath).existsSync()
        ? Uri.file(localPath).toString()
        : null;
    final effectiveDirect = directUrl ?? localUrl;
    List<StreamCandidate> candidates;
    try {
      candidates = effectiveDirect != null
          ? <StreamCandidate>[
              StreamCandidate(
                effectiveDirect,
                localUrl != null ? 'local' : 'direct',
              )
            ]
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
          _fail(
              '"${track.displayTitle}" could not be loaded. Tap retry.', e, st);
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
    if (!_stillValid(generation, intent)) {
      _transitioning = false;
      _setPreparing(false);
      return;
    }

    await _player.setAudioSource(playlist, initialIndex: 0, preload: false);
    if (!_stillValid(generation, intent)) {
      _transitioning = false;
      _setPreparing(false);
      return;
    }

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
    if (shouldPlay) {
      unawaited(_prefetchMore());
      unawaited(_cacheTrackWhilePlaying(track, candidate.url));
    }
  }

  /// Downloads the current song while it is already playing, then attaches
  /// the local path to the track so pause/unpause and replays stay offline.
  Future<void> _cacheTrackWhilePlaying(Track track, String url) async {
    if (url.startsWith('file:')) return;
    final generation = _playGeneration;
    final intent = _intentGeneration;
    final path = await DownloadService.instance.downloadTrack(track, url);
    if (path == null || !_stillValid(generation, intent)) return;
    if (isCurrent(track) && _currentTrack?.localPath == null) {
      _currentTrack = _currentTrack!.copyWith(localPath: path);
      notifyListeners();
    }
    final index = _playlistTracks.indexOf(track);
    if (index >= 0 && _playlistTracks[index].localPath == null) {
      _playlistTracks[index] = _playlistTracks[index].copyWith(localPath: path);
    }
    final queueIndex = _queue.items.indexOf(track);
    if (queueIndex >= 0 && _queue.items[queueIndex].localPath == null) {
      _queue.replaceAt(
        queueIndex,
        _queue.items[queueIndex].copyWith(localPath: path),
      );
    }
  }

  Future<void> playNext() async {
    if (_transitioning) {
      await _settleDjTransition(keepIncoming: _djMetadataSwitched);
    }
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
      if (_transitioning && _djPausedDuringTransition) {
        await _inactivePlayer.play();
        if (intent != _intentGeneration || !_supposedToBePlaying) return;
        // Resume is a new user intent; keep the ramp's guard token in sync.
        _djIntent = intent;
        _resumeDjRamp();
      }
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
      // The old lock release must not tear down a DJ crossfade ramp.
      if (!_transitioning) _transitioning = false;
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
    await _startPlaylist(
      track,
      replaceQueue: false,
      forceRefresh: track.localPath == null,
    );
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
    if (_transitioning) {
      _djIntent = _intentGeneration;
      _pauseDjRamp();
      await _inactivePlayer.pause();
    }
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
      if (_transitioning) {
        await _settleDjTransition(keepIncoming: _djMetadataSwitched);
      }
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
    if (_transitioning) {
      await _settleDjTransition(keepIncoming: false);
    }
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
    if (_transitioning) {
      // Seeking keeps the side already heard after the 50% metadata switch.
      await _settleDjTransition(keepIncoming: _djMetadataSwitched);
    }
    final total = duration;
    final target = total > Duration.zero && position > total ? total : position;
    if (target < Duration.zero) return;
    await _player.seek(target);
    _publishPosition(target, force: true);
    notifyListeners();
  }

  //--------------------------------------------------------------------------
  // A/B DJ transitions. Inactive until setCrossfade() supplies a duration.
  //--------------------------------------------------------------------------

  Duration _durationFor(DjTransitionType type, double seconds) {
    switch (type) {
      case DjTransitionType.crossfade:
        return Duration(milliseconds: (seconds * 1000).round());
      case DjTransitionType.quickBlend:
        return const Duration(seconds: 2);
      case DjTransitionType.fadeOutIn:
      case DjTransitionType.talkOver:
        return const Duration(seconds: 5);
      case DjTransitionType.cut:
        return Duration.zero;
    }
  }

  Duration _effectiveDjDuration() => _durationFor(
        _activeTransitionType,
        _activeCrossfadeSeconds,
      );

  Track? _upcomingTrack() {
    if (_playlist != null && _playlistIndex + 1 < _playlistTracks.length) {
      return _playlistTracks[_playlistIndex + 1];
    }
    return _queue.next;
  }

  /// Resolves the next URL ~20s ahead and parks it on the idle player with
  /// zero volume, so starting a crossfade never waits on the network.
  Future<void> _preloadUpcoming(Duration position) async {
    if (_transitioning || _preloadInFlight) return;
    final next = _upcomingTrack();
    if (next == null) {
      unawaited(_ensureAutoplayCandidates());
      return;
    }
    final total = duration;
    if (total <= Duration.zero || position < total - _kDjPreloadLead) return;
    if (_preloadedTrack == next && _preloadedUrl != null) return;
    final generation = _playGeneration;
    final intent = _intentGeneration;
    _preloadInFlight = true;
    try {
      final url = await extractor.resolveStreamUrl(next);
      if (!_stillValid(generation, intent) || _transitioning) return;
      _preloadedTrack = next;
      _preloadedUrl = url;
      await _prepareIncomingSource(next, url);
    } catch (e, st) {
      _logError('DJ_PRELOAD', e, st);
    } finally {
      _preloadInFlight = false;
    }
  }

  Future<void> _prepareIncomingSource(Track track, String url) async {
    final incoming = _inactivePlayer;
    await incoming.stop();
    await incoming.setAudioSource(
      ConcatenatingAudioSource(children: [_source(track, url)]),
      initialIndex: 0,
      preload: false,
    );
    await incoming.seek(Duration.zero);
    await incoming.setVolume(0);
  }

  Future<void> _maybeStartDjTransition(Duration position) async {
    if (_transitioning ||
        _handlingNaturalEnd ||
        !_player.playing ||
        _repeatMode == RepeatMode.one) {
      return;
    }
    final lead = _effectiveDjDuration();
    if (_activeTransitionType == DjTransitionType.cut || lead <= Duration.zero) {
      // A cut or disabled one-shot must not latch forever.
      _consumeDjTransitionOverride();
      return;
    }
    final total = duration;
    if (total <= lead || position < total - lead) return;
    final next = _upcomingTrack();
    if (next == null) {
      unawaited(_ensureAutoplayCandidates());
      return;
    }
    await _startDjTransition(next);
  }

  Future<void> _startDjTransition(Track next) async {
    if (_transitioning || !djTransitionsEnabled || _currentTrack == null)
      return;
    final generation = _playGeneration;
    final intent = _intentGeneration;
    final transitionType = _activeTransitionType;
    final transitionSeconds = _activeCrossfadeSeconds;
    _transitioning = true;
    _djGeneration = generation;
    _djIntent = intent;
    _djOutgoingSlot = _activeSlot;
    _djIncomingSlot = 1 - _activeSlot;
    _djIncomingTrack = next;
    _djMetadataSwitched = false;
    _djPausedDuringTransition = false;
    _djRampProgress = 0;
    _djRampElapsed = Duration.zero;
    _djTransitionType = transitionType;
    _djDuration = _durationFor(transitionType, transitionSeconds);
    _consumeDjTransitionOverride();

    // Consume the upcoming track now. A failed load puts it back at the front
    // so the ordinary natural-end path can still try it.
    _queue.remove(next);
    _queueRevision++;
    unawaited(_recordCurrentPlay(completedPlay: true));

    final incoming = _playerAt(_djIncomingSlot);
    try {
      final reuse = _preloadedTrack == next && _preloadedUrl != null;
      final url = reuse
          ? _preloadedUrl!
          : await extractor
              .resolveStreamUrl(next)
              .timeout(const Duration(seconds: 10));
      if (!_stillValid(generation, intent)) {
        await _settleDjTransition(keepIncoming: false);
        return;
      }
      _djIncomingUrl = url;
      if (reuse) {
        await incoming.setVolume(0);
      } else {
        await _prepareIncomingSource(next, url);
      }
      if (!_stillValid(generation, intent)) {
        await _settleDjTransition(keepIncoming: false);
        return;
      }
      await incoming.seek(Duration.zero);
      await incoming.play();
      if (!_stillValid(generation, intent)) {
        await _settleDjTransition(keepIncoming: false);
        return;
      }
    } catch (e, st) {
      _logError('DJ_TRANSITION', e, st);
      // Keep the current song audible; do not turn a bad pick into an error.
      if (_stillValid(generation, intent)) {
        await _settleDjTransition(keepIncoming: false);
      }
      return;
    }
    if (!_stillValid(generation, intent)) {
      await _settleDjTransition(keepIncoming: false);
      return;
    }

    final url = _djIncomingUrl;
    if (url == null) {
      await _settleDjTransition(keepIncoming: false);
      return;
    }
    _djIncomingPlaylist = ConcatenatingAudioSource(children: [
      _source(next, url),
    ]);
    unawaited(session.setActive(true));
    _startDjTimer(generation, intent);
  }

  void _startDjTimer(int generation, int intent) {
    _stopDjTimer();
    _djRampStartedAt = DateTime.now();
    _djRampTimer = Timer.periodic(_kDjRampTick, (_) {
      if (!_transitioning || !_stillValid(generation, intent)) {
        _stopDjTimer();
        return;
      }
      final now = DateTime.now();
      _djRampElapsed += now.difference(_djRampStartedAt!);
      _djRampStartedAt = now;
      final total = _djDuration.inMilliseconds;
      final progress = total <= 0
          ? 1.0
          : (_djRampElapsed.inMilliseconds / total).clamp(0.0, 1.0);
      _applyDjRamp(progress, generation: generation, intent: intent);
    });
  }

  void _stopDjTimer() {
    _djRampTimer?.cancel();
    _djRampTimer = null;
    _djRampStartedAt = null;
  }

  void _pauseDjRamp() {
    if (!_transitioning) return;
    _djPausedDuringTransition = true;
    if (_djRampStartedAt != null) {
      _djRampElapsed += DateTime.now().difference(_djRampStartedAt!);
      _djRampStartedAt = null;
    }
    _djRampTimer?.cancel();
    _djRampTimer = null;
  }

  void _resumeDjRamp() {
    if (!_transitioning || !_djPausedDuringTransition) return;
    _djPausedDuringTransition = false;
    _startDjTimer(_djGeneration, _djIntent);
  }

  void _applyDjRamp(
    double progress, {
    required int generation,
    required int intent,
  }) {
    if (!_transitioning || !_stillValid(generation, intent)) return;
    final t = progress.clamp(0.0, 1.0);
    _djRampProgress = t;
    final volumes = DjTransitionCurve.volumes(
      type: _djTransitionType,
      progress: t,
    );
    unawaited(_playerAt(_djOutgoingSlot).setVolume(volumes.outgoing));
    unawaited(_playerAt(_djIncomingSlot).setVolume(volumes.incoming));

    if (!_djMetadataSwitched && t >= 0.5) {
      _djMetadataSwitched = true;
      final incoming = _djIncomingTrack;
      if (incoming != null) {
        _pushPrevious(_currentTrack);
        _currentTrack = incoming;
        _currentPlayRecorded = false;
        _currentReplayed = !_startedTrackKeys.add(_trackKey(incoming));
        _rememberSessionTrack(incoming);
        _playlist = _djIncomingPlaylist;
        _playlistTracks = <Track>[incoming];
        _playlistIndex = 0;
        notifyListeners();
      }
    }
    if (t >= 1) _finishDjTransition(generation: generation, intent: intent);
  }

  void _finishDjTransition({
    required int generation,
    required int intent,
  }) {
    if (!_transitioning || !_stillValid(generation, intent)) return;
    _stopDjTimer();
    final outgoing = _playerAt(_djOutgoingSlot);
    final incoming = _playerAt(_djIncomingSlot);
    unawaited(outgoing.pause());
    unawaited(outgoing.seek(Duration.zero));
    unawaited(outgoing.setVolume(0));
    unawaited(incoming.setVolume(1));
    _activeSlot = _djIncomingSlot;
    _bindActivePlayerSubscriptions();
    _resetDjState();
    notifyListeners();
    unawaited(_prefetchMore());
  }

  void _resetDjState() {
    _stopDjTimer();
    _transitioning = false;
    _djMetadataSwitched = false;
    _djPausedDuringTransition = false;
    _djIncomingTrack = null;
    _djIncomingUrl = null;
    _djIncomingPlaylist = null;
    _djRampProgress = 0;
    _djRampElapsed = Duration.zero;
  }

  /// Ends an in-flight transition without ever leaving both players audible.
  /// Seeking and repeat-one keep the side already presented as current.
  Future<void> _settleDjTransition({required bool keepIncoming}) async {
    if (!_transitioning) return;
    _stopDjTimer();
    final keepSlot = keepIncoming ? _djIncomingSlot : _djOutgoingSlot;
    final dropSlot = 1 - keepSlot;
    final incomingTrack = _djIncomingTrack;
    final drop = _playerAt(dropSlot);
    final keep = _playerAt(keepSlot);
    await drop.pause();
    await drop.setVolume(0);
    await drop.seek(Duration.zero);
    await keep.setVolume(1);
    if (!keepIncoming && incomingTrack != null) {
      _queue.addNextUnique(incomingTrack);
      _queueRevision++;
    }
    if (keepSlot != _activeSlot) {
      _activeSlot = keepSlot;
      _bindActivePlayerSubscriptions();
    }
    _resetDjState();
    notifyListeners();
  }

  //--------------------------------------------------------------------------
  // Stream events
  //--------------------------------------------------------------------------

  void _onRawPosition(Duration position) {
    _publishPosition(position);
    if (!djTransitionsEnabled) return;
    unawaited(_preloadUpcoming(position));
    unawaited(_maybeStartDjTransition(position));
  }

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
    _currentReplayed = !_startedTrackKeys.add(_trackKey(nextTrack));
    _rememberSessionTrack(nextTrack);
    notifyListeners();
    unawaited(_prefetchMore());
  }

  /// Warms curated songs while the current song is still playing so a one-song
  /// queue does not freeze at the end waiting on discovery. The curator is
  /// injectable; production uses [RuleBasedCurator] over the cached extractor.
  Future<void> _ensureAutoplayCandidates() async {
    final track = _currentTrack;
    if (_autoplayLoading || track == null || !_queue.isEmpty) return;
    _autoplayLoading = true;
    final generation = _playGeneration;
    final intent = _intentGeneration;
    try {
      final now = DateTime.now();
      final context = CurationContext(
        currentTrack: track,
        queue: _queue.items,
        recentHistory: _recentTracksForCuration(),
        now: now,
        timeOfDay: now.hour,
        weekday: now.weekday - 1,
      );
      final segment = await _curator
          .curateNext(context)
          .timeout(const Duration(seconds: 6));
      if (!_stillValid(generation, intent) || !_queue.isEmpty) return;
      final songs =
          _songsFromSegment(segment).where(extractor.isSongTrack).toList();
      if (songs.isEmpty) return;
      _queue.addAllUnique(songs, excluding: track);
      _onQueueChanged();
    } catch (e, st) {
      _logError('AUTOPLAY', e, st);
    } finally {
      _autoplayLoading = false;
    }
  }

  List<Track> _songsFromSegment(CuratedSegment? segment) {
    if (segment == null) return const <Track>[];
    final songs = <Track>[];
    for (final track in segment.tracks) {
      if (track.id.isEmpty || songs.contains(track)) continue;
      songs.add(track);
    }
    return songs;
  }

  List<Track> _recentTracksForCuration() => history.entries
      .take(10)
      .map(
        (entry) => Track(
          id: entry.id,
          source: entry.source,
          title: entry.title,
          artist: entry.artist,
          artworkUrl: entry.artworkUrl,
          duration: Duration(seconds: entry.durationSeconds),
        ),
      )
      .toList();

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

  String _trackKey(Track track) => '${track.source}|${track.id}';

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
    final percent = (percentOverride ??
            (total > 0
                ? (played / total) * 100
                : (completedPlay ? 100.0 : 0.0)))
        .clamp(0.0, 100.0)
        .toDouble();
    final skippedEarly = !completedPlay && played < 30000;
    final writes = <Future<void>>[
      history.recordPlay(
        trackId: track.id,
        title: track.displayTitle,
        artist: track.displayArtist,
        source: track.source,
        listenPercent: percent,
        completedPlay: completedPlay,
        artworkUrl: track.artworkUrl,
        durationSeconds: track.duration.inSeconds,
      ),
      _listeningLog.recordPlay(
        trackId: track.id,
        source: track.source,
        title: track.displayTitle,
        artist: track.displayArtist,
        listenPercent: percent,
        completedPlay: completedPlay,
        surface: _playbackSurface,
        skippedEarly: skippedEarly,
        replayed: _currentReplayed,
      ),
    ];
    // Storage must never add a gap before the next song starts, and one store
    // failing must not cancel the other write.
    await Future.wait(
      writes.map(
        (write) => write.catchError((Object error, StackTrace stack) {
          _logError('RECORD_PLAY', error, stack);
        }),
      ),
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
    _stopDjTimer();
    _sleepTimer?.cancel();
    await _stateSubscription?.cancel();
    await _eventSubscription?.cancel();
    await _positionSubscription?.cancel();
    await _sequenceSubscription?.cancel();
    await _interruptionSubscription?.cancel();
    await _noisySubscription?.cancel();
    await _positionController.close();
    await _errorController.close();
    await _playerA.dispose();
    await _playerB?.dispose();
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
