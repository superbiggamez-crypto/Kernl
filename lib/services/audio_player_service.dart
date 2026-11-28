import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:audio_service/audio_service.dart' show MediaItem;

import '../models/playback_queue.dart';
import '../models/track.dart';
import 'extractor_service.dart';
import 'history_manager.dart';

/// Real playback engine built on just_audio.
///
/// Design rules (modeled after Spotify / Apple Music):
///   * The current song lives in [_currentTrack], never in the queue.
///   * The queue is strictly "Up Next".
///   * A song is recorded to history exactly once when it is left.
///   * A natural end advances immediately — no silent countdown.
///   * A dropped HTTP stream is retried from the same position.
///   * Explicit pause cancels every in-flight retry/resume, so paused music
///     stays paused.
///   * If autoplay has nothing to play, the last song stays visible instead of
///     emptying the player screen.
class AudioPlayerService extends ChangeNotifier {
  AudioPlayerService({
    required this.extractor,
    required this.history,
    required this.session,
  }) {
    _interruptionSubscription =
        session.interruptionEventStream.listen(_handleInterruption);
    _startWatchdog();
  }

  final ExtractorService extractor;
  final HistoryManager history;
  final AudioSession session;

  final AudioPlayer _player = AudioPlayer();
  final PlaybackQueue _queue = PlaybackQueue();

  Track? _currentTrack;
  StreamSubscription<PlayerState>? _completionSubscription;
  StreamSubscription<AudioInterruptionEvent>? _interruptionSubscription;

  final StreamController<String> _errorController =
      StreamController<String>.broadcast();

  /// Invalidates in-flight play requests when the user taps another song.
  int _playGeneration = 0;

  /// Invalidates asynchronous work when the user explicitly pauses/plays.
  /// This is what stops a late stream retry from resurrecting paused audio.
  int _intentGeneration = 0;

  bool _supposedToBePlaying = false;
  bool _transitioning = false;
  bool _recovering = false;
  bool _currentPlayRecorded = false;
  bool _resumeAfterInterruption = false;
  int _recoveryAttempts = 0;
  int _stallTicks = 0;
  Duration _lastObservedPosition = Duration.zero;
  Timer? _watchdogTimer;

  /// Short-lived in-memory URL cache. Nothing is written to disk.
  static const Duration _streamCacheTtl = Duration(minutes: 10);
  final Map<String, _CachedStream> _streamCache = {};

  //--------------------------------------------------------------------------
  // Read-only state
  //--------------------------------------------------------------------------

  Stream<String> get errorStream => _errorController.stream;
  Stream<PlayerState> get playerStateStream => _player.playerStateStream;
  Stream<Duration> get positionStream => _player.positionStream;
  Stream<Duration?> get durationStream => _player.durationStream;

  bool get isPlaying => _player.playing;
  Track? get currentTrack => _currentTrack;
  List<Track> get queue => _queue.items;
  int get upcomingCount => _queue.length;
  Duration get position => _player.position;
  Duration get duration => _player.duration ?? Duration.zero;

  Track? get nextTrack => _queue.next;

  bool isCurrent(Track track) => _currentTrack != null &&
      _currentTrack!.id == track.id &&
      _currentTrack!.source == track.source;

  bool isQueued(Track track) => _queue.contains(track);

  //--------------------------------------------------------------------------
  // Queue
  //--------------------------------------------------------------------------

  /// Play [track] now and put the rest of [context] after it.
  Future<void> playNow(Track track, {List<Track>? context}) async {
    _queue.playNow(track, context ?? _queue.items);
    notifyListeners();
    await playTrack(track);
  }

  /// Add songs to Up Next without touching what is playing now.
  void queueAll(List<Track> tracks, {Track? excluding}) {
    _queue.addAllUnique(tracks, excluding: excluding);
    notifyListeners();
  }

  void enqueue(Track track, {Track? excluding}) =>
      queueAll([track], excluding: excluding);

  void removeFromQueue(Track track) {
    _queue.remove(track);
    notifyListeners();
  }

  void clearQueue() {
    _queue.clear();
    notifyListeners();
  }

  void moveTrackTo(int oldIndex, int newIndex) {
    _queue.move(oldIndex, newIndex);
    notifyListeners();
  }

  /// "Play from here": selected song plays next, earlier queue items are gone.
  Future<void> playQueueItemAt(int index) async {
    final track = _queue.playFromHere(index);
    if (track == null) return;
    notifyListeners();
    await playTrack(track);
  }

  //--------------------------------------------------------------------------
  // Playback
  //--------------------------------------------------------------------------

  /// Resolves the REAL audio-only stream URL and streams it with HTTP range
  /// requests. The URL is kept in memory only for a short retry window.
  Future<void> playTrack(Track track) async {
    final generation = ++_playGeneration;
    final intent = ++_intentGeneration;

    _transitioning = true;
    _recovering = false;
    _supposedToBePlaying = false;
    _currentPlayRecorded = false;
    _recoveryAttempts = 0;
    _resetStallDetection();

    _stopCompletionListener();
    _currentTrack = track;
    notifyListeners();

    await _player.stop();
    if (!_stillValid(generation, intent)) return;

    String streamUrl;
    try {
      streamUrl = await _resolveUrl(track);
    } catch (e) {
      if (_stillValid(generation, intent)) {
        _transitioning = false;
        _emitError('Could not load "${track.title}": $e');
        rethrow;
      }
      return;
    }
    if (!_stillValid(generation, intent)) return;

    try {
      final started = await _setSourceAndPlay(
        track,
        streamUrl,
        generation,
        intent,
      );
      if (!started) {
        if (_isCurrent(generation)) _transitioning = false;
        return;
      }
    } catch (e) {
      // A cached URL can go stale. Drop it and try one fresh resolve.
      _invalidateStream(track);
      if (!_stillValid(generation, intent)) return;
      try {
        final freshUrl = await _resolveUrl(track, forceRefresh: true);
        if (!_stillValid(generation, intent)) return;
        final started = await _setSourceAndPlay(
          track,
          freshUrl,
          generation,
          intent,
        );
        if (!started) {
          if (_isCurrent(generation)) _transitioning = false;
          return;
        }
      } catch (retryError, retryStack) {
        if (_stillValid(generation, intent)) {
          _transitioning = false;
          _emitError('Could not play "${track.title}": $retryError');
          debugPrint(
            '[AudioPlayerService] retry failed: $retryError\n$retryStack',
          );
          rethrow;
        }
        return;
      }
    }

    _transitioning = false;
    _supposedToBePlaying = true;
    _listenForCompletion(generation, intent);
    notifyListeners();
  }

  /// Advance to the next queued song, or auto-fill with related songs.
  Future<void> playNext() async {
    final generation = _playGeneration;
    final intent = _intentGeneration;

    final queued = _queue.takeNext();
    if (queued != null) {
      if (_stillValid(generation, intent)) {
        notifyListeners();
        await playTrack(queued);
      }
      return;
    }

    final current = _currentTrack;
    if (current != null) {
      try {
        final related = (await extractor
                .getRelated(current, limit: 10)
                .timeout(const Duration(seconds: 20)))
            .where(extractor.isSongTrack)
            .toList();
        if (!_stillValid(generation, intent)) return;
        _queue.addAllUnique(related, excluding: current);
        final suggested = _queue.takeNext();
        if (suggested != null) {
          notifyListeners();
          await playTrack(suggested);
          return;
        }
      } catch (e) {
        if (_stillValid(generation, intent)) {
          _emitError('Autoplay could not find another song: $e');
        }
      }
    }

    if (!_stillValid(generation, intent)) return;
    // Keep the finished song visible. The Player tab must never go blank.
    _supposedToBePlaying = false;
    await _player.stop();
    notifyListeners();
  }

  /// Previous button restarts the current song, like most streaming apps.
  Future<void> playPrevious() async {
    final track = _currentTrack;
    if (track != null) await playTrack(track);
  }

  Future<void> togglePlayPause() async {
    if (_player.playing) {
      await pause();
      return;
    }
    if (_currentTrack == null || _transitioning) return;

    final intent = ++_intentGeneration;
    _supposedToBePlaying = true;
    try {
      await session.setActive(true);
      if (intent != _intentGeneration || !_supposedToBePlaying) return;
      await _player.play();
      if (intent != _intentGeneration) return;
      notifyListeners();
    } catch (e) {
      if (intent == _intentGeneration) {
        _supposedToBePlaying = false;
        _emitError('Could not resume playback: $e');
      }
      rethrow;
    }
  }

  Future<void> pause() async {
    // Cancel anything that is still resolving a stream or waiting on a timer.
    _intentGeneration++;
    _supposedToBePlaying = false;
    _recovering = false;
    _resumeAfterInterruption = false;
    _resetStallDetection();
    await _player.pause();
    notifyListeners();
  }

  /// Manual skip: record the partial listen once, then play immediately.
  Future<void> skipCurrent() async {
    final generation = _playGeneration;
    await _recordCurrentPlay(completedPlay: false);
    if (!_isCurrent(generation)) return;
    await playNext();
  }

  Future<void> seekTo(Duration position) async {
    final total = duration;
    final target = total > Duration.zero && position > total
        ? total
        : position;
    await _player.seek(target);
    _resetStallDetection();
    notifyListeners();
  }

  //--------------------------------------------------------------------------
  // Completion, watchdog, interruptions
  //--------------------------------------------------------------------------

  void _listenForCompletion(int generation, int intent) {
    _stopCompletionListener();
    _completionSubscription = _player.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed &&
          _stillValid(generation, intent)) {
        unawaited(_handleNaturalEnd(generation, intent));
      }
    });
  }

  void _stopCompletionListener() {
    _completionSubscription?.cancel();
    _completionSubscription = null;
  }

  Future<void> _handleNaturalEnd(int generation, int intent) async {
    if (!_stillValid(generation, intent) || _transitioning) return;
    await _recordCurrentPlay(completedPlay: true);
    if (!_stillValid(generation, intent)) return;
    await playNext();
  }

  /// If a range stream dies without emitting a completion, just_audio can sit
  /// in a stopped state. Detect a real stall (not a user pause) and recover.
  void _startWatchdog() {
    _watchdogTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_supposedToBePlaying ||
          _transitioning ||
          _recovering ||
          _currentTrack == null ||
          _player.playing) {
        _resetStallDetection();
        return;
      }

      final state = _player.processingState;
      if (state == ProcessingState.buffering ||
          state == ProcessingState.loading ||
          state == ProcessingState.completed) {
        _resetStallDetection();
        return;
      }

      final played = position;
      final total = duration;
      final stoppedEarly = played > const Duration(seconds: 1) &&
          total > played + const Duration(seconds: 3);
      if (!stoppedEarly) {
        _resetStallDetection();
        return;
      }

      if (played == _lastObservedPosition) {
        _stallTicks++;
      } else {
        _lastObservedPosition = played;
        _stallTicks = 1;
      }

      // Two quiet ticks (~10s) avoids reacting to a brief network hiccup.
      if (_stallTicks < 2) return;
      _stallTicks = 0;
      unawaited(_recoverFromStreamError());
    });
  }

  Future<void> _recoverFromStreamError() async {
    if (_recovering) return;
    final track = _currentTrack;
    if (!_supposedToBePlaying || track == null || _transitioning) return;

    final generation = _playGeneration;
    final intent = _intentGeneration;
    if (!_stillValid(generation, intent)) return;

    _recovering = true;
    try {
      if (_recoveryAttempts >= 2) {
        if (_stillValid(generation, intent)) {
          _emitError('Stream kept dropping. Moving to the next song.');
          await _recordCurrentPlay(completedPlay: false);
          if (_stillValid(generation, intent)) await playNext();
        }
        return;
      }

      _recoveryAttempts++;
      final resumeAt = position;
      _invalidateStream(track);

      String url;
      try {
        url = await _resolveUrl(track, forceRefresh: true);
      } catch (e) {
        if (_stillValid(generation, intent)) {
          _emitError('Playback dropped. Moving on: $e');
          await _recordCurrentPlay(completedPlay: false);
          if (_stillValid(generation, intent)) await playNext();
        }
        return;
      }

      if (!_stillValid(generation, intent)) return;
      _transitioning = true;
      final started = await _setSourceAndPlay(
        track,
        url,
        generation,
        intent,
        initialPosition: resumeAt,
      );
      if (!started) {
        if (_isCurrent(generation)) _transitioning = false;
        return;
      }
      _transitioning = false;
      _resetStallDetection();
      notifyListeners();
    } finally {
      _recovering = false;
    }
  }

  void _handleInterruption(AudioInterruptionEvent event) {
    if (event.begin) {
      _resumeAfterInterruption = _supposedToBePlaying && _player.playing;
      return;
    }
    if (!_resumeAfterInterruption) return;
    _resumeAfterInterruption = false;
    if (!_supposedToBePlaying || _player.playing || _currentTrack == null) {
      return;
    }
    unawaited(_resumePlaybackAfterInterruption());
  }

  Future<void> _resumePlaybackAfterInterruption() async {
    if (!_supposedToBePlaying || _currentTrack == null) return;
    final intent = _intentGeneration;
    try {
      await session.setActive(true);
      if (intent != _intentGeneration || !_supposedToBePlaying) return;
      if (!_player.playing) await _player.play();
      if (intent != _intentGeneration) return;
      notifyListeners();
    } catch (e) {
      if (intent == _intentGeneration) {
        _emitError('Could not resume after interruption: $e');
      }
    }
  }

  Future<bool> _setSourceAndPlay(
    Track track,
    String streamUrl,
    int generation,
    int intent, {
    Duration? initialPosition,
  }) async {
    await _player.stop();
    if (!_stillValid(generation, intent)) return false;

    await _player.setAudioSource(
      _audioSource(track, streamUrl),
      initialPosition: initialPosition,
      preload: false,
    );
    if (!_stillValid(generation, intent)) return false;

    await _player.play();
    return _stillValid(generation, intent);
  }

  AudioSource _audioSource(Track track, String streamUrl) => AudioSource.uri(
        Uri.parse(streamUrl),
        headers: extractor.streamHeaders(track.source),
        tag: MediaItem(
          id: track.id,
          title: track.title,
          artist: track.artist,
          album: 'Kernl 2.0',
          artUri: Uri.tryParse(track.artworkUrl ?? ''),
          duration: track.duration.inMilliseconds > 0 ? track.duration : null,
        ),
      );

  Future<String> _resolveUrl(Track track, {bool forceRefresh = false}) async {
    final key = '${track.source}|${track.id}';
    final cached = _streamCache[key];
    if (!forceRefresh &&
        cached != null &&
        DateTime.now().isBefore(cached.expiresAt)) {
      return cached.url;
    }

    final url = await extractor
        .resolveStreamUrl(track)
        .timeout(const Duration(seconds: 25));
    _streamCache[key] = _CachedStream(
      url,
      DateTime.now().add(_streamCacheTtl),
    );
    return url;
  }

  void _invalidateStream(Track track) =>
      _streamCache.remove('${track.source}|${track.id}');

  void _resetStallDetection() {
    _stallTicks = 0;
    _lastObservedPosition = Duration.zero;
  }

  bool _isCurrent(int generation) => generation == _playGeneration;

  bool _stillValid(int generation, int intent) =>
      generation == _playGeneration && intent == _intentGeneration;

  void _emitError(String message) {
    debugPrint('[AudioPlayerService] $message');
    if (!_errorController.isClosed) _errorController.add(message);
  }

  //--------------------------------------------------------------------------
  // History
  //--------------------------------------------------------------------------

  Future<void> _recordCurrentPlay({required bool completedPlay}) async {
    final track = _currentTrack;
    if (track == null || _currentPlayRecorded) return;
    _currentPlayRecorded = true;

    final percent = duration.inMilliseconds > 0
        ? (position.inMilliseconds / duration.inMilliseconds) * 100
        : (completedPlay ? 100.0 : 0.0);
    await history.recordPlay(
      trackId: track.id,
      title: track.title,
      artist: track.artist,
      source: track.source,
      listenPercent: percent.clamp(0, 100),
      completedPlay: completedPlay,
      artworkUrl: track.artworkUrl,
      durationSeconds: track.duration.inSeconds,
    );
  }

  @override
  Future<void> dispose() async {
    _playGeneration++;
    _intentGeneration++;
    _supposedToBePlaying = false;
    _watchdogTimer?.cancel();
    _stopCompletionListener();
    _streamCache.clear();
    await _interruptionSubscription?.cancel();
    await _player.dispose();
    await _errorController.close();
    super.dispose();
  }
}

class _CachedStream {
  final String url;
  final DateTime expiresAt;

  const _CachedStream(this.url, this.expiresAt);
}
