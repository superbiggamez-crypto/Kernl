import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart'
    show MediaItem;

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
///   * If autoplay has nothing to play, an error is surfaced instead of
///     silently going quiet.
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

  bool _supposedToBePlaying = false;
  bool _transitioning = false;
  bool _currentPlayRecorded = false;
  bool _resumeAfterInterruption = false;
  int _recoveryAttempts = 0;
  Timer? _watchdogTimer;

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
  /// requests. The URL is used once and never persisted.
  Future<void> playTrack(Track track) async {
    final generation = ++_playGeneration;
    _transitioning = true;
    _supposedToBePlaying = false;
    _currentPlayRecorded = false;
    _recoveryAttempts = 0;

    _stopCompletionListener();
    _currentTrack = track;
    notifyListeners();

    await _player.stop();
    if (!_isCurrent(generation)) return;

    String streamUrl;
    try {
      streamUrl = await extractor
          .resolveStreamUrl(track)
          .timeout(const Duration(seconds: 30));
    } catch (e) {
      if (_isCurrent(generation)) {
        _transitioning = false;
        _emitError('Could not load "${track.title}": $e');
        rethrow;
      }
      return;
    }
    if (!_isCurrent(generation)) return;

    try {
      await _player.setAudioSource(
        _audioSource(track, streamUrl),
        preload: false,
      );
      if (!_isCurrent(generation)) return;
      await _player.play();
    } catch (e, st) {
      if (_isCurrent(generation)) {
        _transitioning = false;
        _emitError('Could not play "${track.title}": $e');
        debugPrint('[AudioPlayerService] setAudioSource/play failed: $e\n$st');
        rethrow;
      }
      return;
    }

    _transitioning = false;
    _supposedToBePlaying = true;
    _listenForCompletion(generation);
    notifyListeners();
  }

  /// Advance to the next queued song, or auto-fill with related songs.
  Future<void> playNext() async {
    final generation = _playGeneration;

    final queued = _queue.takeNext();
    if (queued != null) {
      notifyListeners();
      await playTrack(queued);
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
        _queue.addAllUnique(related, excluding: current);
        final suggested = _queue.takeNext();
        if (suggested != null && _isCurrent(generation)) {
          notifyListeners();
          await playTrack(suggested);
          return;
        }
      } catch (e) {
        if (_isCurrent(generation)) {
          _emitError('Autoplay could not find another song: $e');
        }
      }
    }

    if (!_isCurrent(generation)) return;
    _supposedToBePlaying = false;
    _currentTrack = null;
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
    if (_currentTrack == null) return;

    try {
      await session.setActive(true);
      _supposedToBePlaying = true;
      await _player.play();
      notifyListeners();
    } catch (e) {
      _supposedToBePlaying = false;
      _emitError('Could not resume playback: $e');
      rethrow;
    }
  }

  Future<void> pause() async {
    _supposedToBePlaying = false;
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
    notifyListeners();
  }

  //--------------------------------------------------------------------------
  // Completion, watchdog, interruptions
  //--------------------------------------------------------------------------

  void _listenForCompletion(int generation) {
    _stopCompletionListener();
    _completionSubscription = _player.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed) {
        unawaited(_handleNaturalEnd(generation));
      }
    });
  }

  void _stopCompletionListener() {
    _completionSubscription?.cancel();
    _completionSubscription = null;
  }

  Future<void> _handleNaturalEnd(int generation) async {
    if (!_isCurrent(generation) || _transitioning) return;
    await _recordCurrentPlay(completedPlay: true);
    if (!_isCurrent(generation)) return;
    await playNext();
  }

  /// If a range stream dies without emitting a completion, just_audio can sit
  /// in a stopped state. Detect that and recover instead of going silent.
  void _startWatchdog() {
    _watchdogTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!_supposedToBePlaying || _transitioning || _player.playing) return;
      if (_player.processingState == ProcessingState.buffering ||
          _player.processingState == ProcessingState.loading ||
          _player.processingState == ProcessingState.completed) {
        return;
      }

      final played = position;
      final total = duration;
      final stoppedEarly = played > const Duration(seconds: 1) &&
          total > played + const Duration(seconds: 3);
      if (stoppedEarly) unawaited(_recoverFromStreamError());
    });
  }

  Future<void> _recoverFromStreamError() async {
    final track = _currentTrack;
    if (!_supposedToBePlaying || track == null || _transitioning) return;

    final generation = _playGeneration;
    if (_recoveryAttempts >= 2) {
      _emitError('Stream kept dropping. Moving to the next song.');
      await _recordCurrentPlay(completedPlay: false);
      if (_isCurrent(generation)) await playNext();
      return;
    }

    _recoveryAttempts++;
    final resumeAt = position;

    try {
      final url = await extractor
          .resolveStreamUrl(track)
          .timeout(const Duration(seconds: 25));
      if (!_isCurrent(generation) || !_supposedToBePlaying) return;

      _transitioning = true;
      await _player.stop();
      await _player.setAudioSource(
        _audioSource(track, url),
        initialPosition: resumeAt,
        preload: false,
      );
      if (!_isCurrent(generation)) return;
      await _player.play();
      _transitioning = false;
      _supposedToBePlaying = true;
      notifyListeners();
    } catch (e) {
      if (!_isCurrent(generation)) return;
      _transitioning = false;
      _emitError('Playback dropped. Moving on: $e');
      await _recordCurrentPlay(completedPlay: false);
      await playNext();
    }
  }

  void _handleInterruption(AudioInterruptionEvent event) {
    if (event.begin) {
      _resumeAfterInterruption = _player.playing;
      return;
    }
    if (!_resumeAfterInterruption) return;
    _resumeAfterInterruption = false;
    unawaited(_resumePlaybackAfterInterruption());
  }

  Future<void> _resumePlaybackAfterInterruption() async {
    if (_currentTrack == null) return;
    try {
      await session.setActive(true);
      if (!_player.playing) await _player.play();
      _supposedToBePlaying = true;
      notifyListeners();
    } catch (e) {
      _emitError('Could not resume after interruption: $e');
    }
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

  bool _isCurrent(int generation) => generation == _playGeneration;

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
    _supposedToBePlaying = false;
    _watchdogTimer?.cancel();
    _stopCompletionListener();
    await _interruptionSubscription?.cancel();
    await _player.dispose();
    await _errorController.close();
    super.dispose();
  }
}
