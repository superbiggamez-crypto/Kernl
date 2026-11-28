import 'dart:async';

import 'package:audio_service/audio_service.dart' show MediaItem;
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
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
class AudioPlayerService extends ChangeNotifier {
  AudioPlayerService({
    required this.extractor,
    required this.history,
    required this.session,
  }) {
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

  final AudioPlayer _player = AudioPlayer();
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
  bool _extendingPlaylist = false;
  bool _currentPlayRecorded = false;
  bool _resumeAfterInterruption = false;

  bool _preparing = false;
  String? _playbackError;
  Timer? _readyTimer;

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

  //--------------------------------------------------------------------------
  // Queue
  //--------------------------------------------------------------------------

  Future<void> playNow(Track track, {List<Track>? context}) async {
    _queue.playNow(track, context ?? _queue.items);
    notifyListeners();
    await _startPlaylist(track, replaceQueue: false);
  }

  void queueAll(List<Track> tracks, {Track? excluding}) {
    _queue.addAllUnique(tracks, excluding: excluding);
    _onQueueChanged();
  }

  void enqueue(Track track, {Track? excluding}) =>
      queueAll(<Track>[track], excluding: excluding);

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
    notifyListeners();
    if (_currentTrack != null && !_transitioning && _playlist != null) {
      unawaited(_rebuildPlaylistPreservingPosition());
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

    String url;
    try {
      url = directUrl ??
          await _resolveForPlay(
            track,
            generation,
            intent,
            forceRefresh: forceRefresh,
          );
    } catch (e, st) {
      _logError('RESOLVE', e, st);
      if (_stillValid(generation, intent)) {
        _transitioning = false;
        _fail('"${track.displayTitle}" could not be loaded. Tap retry.', e, st);
      } else {
        _releaseStaleTransition(generation, intent);
      }
      return;
    }
    if (!_stillValid(generation, intent)) {
      _releaseStaleTransition(generation, intent);
      return;
    }

    await _installPlaylist(
      track: track,
      currentUrl: url,
      // Do not hold the first audible frame behind resolution of future
      // tracks. _prefetchMore adds those sources immediately afterwards.
      upcoming: const <_ResolvedTrack>[],
      generation: generation,
      intent: intent,
      initialPosition: initialPosition,
      shouldPlay: shouldPlay,
    );
  }

  Future<String> _resolveForPlay(
    Track track,
    int generation,
    int intent, {
    bool forceRefresh = false,
  }) async {
    try {
      return await extractor.resolveStreamUrl(
        track,
        forceRefresh: forceRefresh,
      );
    } catch (e, st) {
      _logError('RESOLVE_FIRST', e, st);
      if (!_stillValid(generation, intent)) rethrow;
      extractor.invalidateStreamUrl(track);
      return extractor.resolveStreamUrl(track, forceRefresh: true);
    }
  }

  Future<void> _installPlaylist({
    required Track track,
    required String currentUrl,
    required List<_ResolvedTrack> upcoming,
    required int generation,
    required int intent,
    Duration? initialPosition,
    required bool shouldPlay,
  }) async {
    _playlistTracks = <Track>[
      track,
      ...upcoming.map((item) => item.track),
    ];
    final children = <AudioSource>[
      _source(track, currentUrl),
      ...upcoming.map((item) => _source(item.track, item.url)),
    ];
    final playlist = ConcatenatingAudioSource(children: children);
    _playlist = playlist;
    _playlistIndex = 0;

    unawaited(_debugInspectUrl(track, currentUrl));

    try {
      await _player.stop();
      if (!_stillValid(generation, intent)) {
        _releaseStaleTransition(generation, intent);
        return;
      }
      await _player.setAudioSource(playlist, initialIndex: 0, preload: false);
      if (!_stillValid(generation, intent)) {
        _releaseStaleTransition(generation, intent);
        return;
      }
      _startReadyWatchdog(generation, intent);

      if (initialPosition != null && initialPosition > Duration.zero) {
        await _player.seek(initialPosition);
        if (!_stillValid(generation, intent)) {
          _releaseStaleTransition(generation, intent);
          return;
        }
      }

      await session.setActive(true);
      await _player.setVolume(1);
      await _player.setSpeed(1);
      if (!_stillValid(generation, intent)) {
        _releaseStaleTransition(generation, intent);
        return;
      }
      if (shouldPlay) await _player.play();
    } catch (e, st) {
      _logError('INSTALL', e, st);
      if (_stillValid(generation, intent)) {
        _fail('Could not start "${track.displayTitle}". Tap retry.', e, st);
      }
      return;
    }

    if (!_stillValid(generation, intent)) {
      _releaseStaleTransition(generation, intent);
      return;
    }
    _transitioning = false;
    _supposedToBePlaying = shouldPlay;
    _setPreparing(false);
    notifyListeners();
    if (shouldPlay) unawaited(_prefetchMore());
  }

  Future<void> _rebuildPlaylistPreservingPosition() async {
    final track = _currentTrack;
    if (track == null) return;
    final generation = _playGeneration;
    final intent = _intentGeneration;
    final resumeAt = position;
    final wasPlaying = _player.playing;

    try {
      final url = await extractor.resolveStreamUrl(track);
      if (!_stillValid(generation, intent)) return;
      await _installPlaylist(
        track: track,
        currentUrl: url,
        upcoming: const <_ResolvedTrack>[],
        generation: generation,
        intent: intent,
        initialPosition: resumeAt,
        shouldPlay: wasPlaying,
      );
    } catch (e, st) {
      _logError('REBUILD_QUEUE', e, st);
      if (_stillValid(generation, intent)) {
        _emitError('Could not refresh the queue. Playback continues.');
      }
    }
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
      try {
        final related = await extractor
            .getRelated(_currentTrack!, limit: 8)
            .timeout(const Duration(seconds: 8));
        if (!_stillValid(generation, intent)) return;
        final songs = related.where(extractor.isSongTrack).toList();
        if (songs.isNotEmpty) {
          _queue.addAllUnique(songs, excluding: _currentTrack);
          next = _queue.takeNext();
        }
      } catch (e, st) {
        _logError('AUTOPLAY', e, st);
        // Autoplay is optional; keep the finished song visible.
      }
    }

    if (!_stillValid(generation, intent)) return;
    if (next == null) {
      _supposedToBePlaying = false;
      await _player.stop();
      notifyListeners();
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
    final track = _currentTrack;
    if (track == null) return;

    if (_playlist == null || _player.processingState == ProcessingState.idle) {
      await _startPlaylist(track, replaceQueue: false);
      return;
    }

    final intent = ++_intentGeneration;
    _supposedToBePlaying = true;
    try {
      await session.setActive(true);
      if (intent != _intentGeneration || !_supposedToBePlaying) return;
      await _player.play();
      if (intent == _intentGeneration) notifyListeners();
    } catch (e, st) {
      _logError('RESUME', e, st);
      if (intent == _intentGeneration) {
        _supposedToBePlaying = false;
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
    if (_currentTrack != null && !_player.playing) await togglePlayPause();
  }

  Future<void> pause() async {
    _intentGeneration++;
    _supposedToBePlaying = false;
    _resumeAfterInterruption = false;
    await _player.pause();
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

  void _onPlayerState(PlayerState state) {
    if (state.processingState == ProcessingState.ready) {
      _readyTimer?.cancel();
      _readyTimer = null;
      if (_preparing) _setPreparing(false);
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
          await _player.play();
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
    _pushPrevious(previous);
    _playlistIndex = index;
    _currentTrack = nextTrack;
    _currentPlayRecorded = false;
    notifyListeners();
    unawaited(_prefetchMore());
  }

  Future<void> _prefetchMore() async {
    final next = _queue.items.take(3).toList();
    // Warm extra URLs independently. One slow provider response must not hold
    // back the nearest next track from being added to the native playlist.
    for (final track in next) {
      unawaited(extractor.prefetchStreamUrl(track));
    }
    if (_playlist != null && _playlistIndex >= _playlistTracks.length - 2) {
      await _extendPlaylist();
    }
  }

  Future<void> _extendPlaylist() async {
    final playlist = _playlist;
    final generation = _playGeneration;
    final intent = _intentGeneration;
    if (playlist == null ||
        _extendingPlaylist ||
        !_stillValid(generation, intent)) {
      return;
    }
    _extendingPlaylist = true;

    try {
      final candidates = _queue.items
          .where((track) => !_playlistTracks.contains(track))
          .take(2)
          .toList();
      for (final track in candidates) {
        try {
          final url = await extractor.resolveStreamUrl(track);
          if (!_stillValid(generation, intent) || _playlist != playlist) return;
          // Add each source as it resolves instead of waiting for every
          // upcoming source. This keeps the immediate next transition warm.
          await playlist.add(_source(track, url));
          _playlistTracks.add(track);
        } catch (e, st) {
          _logError('EXTEND_QUEUE ${track.id}', e, st);
        }
      }
    } finally {
      _extendingPlaylist = false;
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
    final uri = Uri.parse(url);
    if (uri.scheme != 'https') {
      debugPrint('KERNL_STREAM blocked by ATS (non-HTTPS): ${_safeUrl(url)}');
      return;
    }
    try {
      final response = await http.get(
        uri,
        headers: const <String, String>{'Range': 'bytes=0-1023'},
      ).timeout(const Duration(seconds: 6));
      debugPrint(
        'KERNL_STREAM range ${response.statusCode} '
        '${response.headers['content-type'] ?? 'no-content-type'} '
        '${response.bodyBytes.length}B ${_safeUrl(url)}',
      );
    } catch (e, st) {
      debugPrint('KERNL_STREAM range probe failed: $e\n$st');
    }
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
