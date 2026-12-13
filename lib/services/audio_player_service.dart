import 'dart:async';
import 'dart:io';

import 'package:media_kit/media_kit.dart' as media_kit;
import 'package:flutter/foundation.dart';

import '../models/track.dart';
import 'dj/dj_controller.dart';
import 'extractor_service.dart';
import 'history_manager.dart';
import 'sponsorblock_service.dart';

/// Real playback engine using media_kit (libmpv) for cross-platform audio.
///
/// Uses media_kit which handles HTTP headers, Range requests,
/// gapless playback, and crossfade natively on Linux desktop.
class AudioPlayerService extends ChangeNotifier {
  AudioPlayerService({
    required this.extractor,
    required this.history,
  });

  final ExtractorService extractor;
  final HistoryManager history;

  final media_kit.Player _player = media_kit.Player();
  Track? _currentTrack;
  List<Track> _queue = [];
  Timer? _autoSkipTimer;
  bool _userIntervened = false;
  String? _errorMessage;

  /// Local tracking of playlist mode since media_kit doesn't expose it via configuration getter
  media_kit.PlaylistMode _playlistMode = media_kit.PlaylistMode.none;

  // SponsorBlock integration
  final SponsorBlockService _sponsorBlock = SponsorBlockService();
  List<SponsorSegment> _currentSegments = [];
  Timer? _segmentSkipTimer;
  bool _skipSegmentsEnabled = true;

  // Stream-based accessors for UI binding
  final StreamController<Duration> _positionController = StreamController<Duration>.broadcast();
  final StreamController<Duration?> _durationController = StreamController<Duration?>.broadcast();

  Stream<Duration> get positionStream => _player.stream.position;
  Stream<Duration?> get durationStream => _player.stream.duration;

  //--------------------------------------------------------------------------
  // Read-only state
  //--------------------------------------------------------------------------

  bool get isPlaying => _player.state.playing;
  Track? get currentTrack => _currentTrack;
  List<Track> get queue => List.unmodifiable(_queue);
  Duration get position => _player.state.position;
  Duration get duration => _player.state.duration != Duration.zero ? _player.state.duration : (_currentTrack?.duration ?? Duration.zero);

  bool get isAutoSkipCountdownActive => _autoSkipTimer != null && !_userIntervened;

  PlaybackUiState get uiState {
    if (_currentTrack == null) return PlaybackUiState.idle;
    if (isPlaying) return PlaybackUiState.playing;
    return PlaybackUiState.paused;
  }

  ProcessingState get processingState {
    if (_currentTrack == null) return ProcessingState.idle;
    // Use state properties directly since media_kit 1.2.6 doesn't have a status enum
    if (!_player.state.playing && _player.state.completed) {
      return ProcessingState.completed;
    }
    if (_player.state.buffering) {
      return ProcessingState.buffering;
    }
    if (_player.state.playing) {
      return ProcessingState.ready;
    }
    // Check if we're in a loading state (no position yet, not playing, not completed)
    if (_player.state.position == Duration.zero && !_player.state.playing) {
      return ProcessingState.loading;
    }
    return ProcessingState.paused;
  }

  String get playbackError => _errorMessage ?? '';

  LoopMode get loopMode {
    switch (_playlistMode) {
      case media_kit.PlaylistMode.none:
        return LoopMode.off;
      case media_kit.PlaylistMode.single:
        return LoopMode.one;
      case media_kit.PlaylistMode.loop:
        return LoopMode.all;
    }
  }

  bool get shuffleOn => false; // media_kit doesn't have built-in shuffle

  RepeatMode get repeatMode {
    switch (_playlistMode) {
      case media_kit.PlaylistMode.none:
        return RepeatMode.off;
      case media_kit.PlaylistMode.single:
        return RepeatMode.one;
      case media_kit.PlaylistMode.loop:
        return RepeatMode.all;
    }
  }

  //--------------------------------------------------------------------------
  // Queue
  //--------------------------------------------------------------------------

  void setQueue(List<Track> tracks) {
    _queue
      ..clear()
      ..addAll(tracks);
    notifyListeners();
  }

  void addToQueue(List<Track> tracks) {
    _queue.addAll(tracks);
    notifyListeners();
  }

  void addTrack(Track track) {
    _queue.add(track);
    notifyListeners();
  }

  void insertAtFront(List<Track> tracks) {
    _queue.insertAll(0, tracks);
    notifyListeners();
  }

  void removeFromQueue(Track track) {
    _queue.removeWhere((Track t) => t.id == track.id && t.source == track.source);
    notifyListeners();
  }

  bool isQueued(Track track) {
    return _queue.any((Track t) => t.id == track.id && t.source == track.source);
  }

  bool isCurrent(Track track) {
    return _currentTrack?.id == track.id && _currentTrack?.source == track.source;
  }

  Future<void> playQueueItemAt(int index) async {
    if (index < 0 || index >= _queue.length) return;
    await playTrack(_queue[index]);
  }

  void enqueue(Track track) {
    addTrack(track);
  }

  void queueAll(List<Track> tracks) {
    _queue.addAll(tracks);
    notifyListeners();
  }

  void clearQueue() {
    _queue.clear();
    notifyListeners();
  }

  int get upcomingCount => _queue.length;

  //--------------------------------------------------------------------------
  // Playback
  //--------------------------------------------------------------------------

  /// Play a specific track immediately.
  Future<void> playTrack(Track track) async {
    await _playTrackWithRetry(track);
  }

  /// Internal: play track without retry (single attempt).
  Future<void> _playTrackInternal(Track track) async {
    _stopAutoSkipTimer();
    _userIntervened = false;
    _currentTrack = track;
    notifyListeners();

    // Resolve the REAL stream URL with timeout
    String streamUrl;
    try {
      streamUrl = await extractor.resolveStreamUrl(track).timeout(
        const Duration(seconds: 15),
        onTimeout: () => throw TimeoutException('Stream resolution timed out'),
      );
      debugPrint('[AudioPlayerService] Resolved stream URL for ${track.title}');
    } catch (e) {
      debugPrint('[AudioPlayerService] resolveStreamUrl failed: $e');
      rethrow;
    }

    // Use prefetched URL if it matches current track
    if (_prefetchedNextTrack?.id == track.id && _prefetchedNextUrl != null) {
      streamUrl = _prefetchedNextUrl!;
      _prefetchedNextUrl = null;
      _prefetchedNextTrack = null;
    }

    // Prepare headers for media_kit
    final ip = extractor.randomIp();
    final headers = {
      'User-Agent': 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36',
      'Origin': 'https://music.youtube.com',
      'Referer': 'https://music.youtube.com/',
      'Accept': '*/*',
      'X-Goog-Api-Key': extractor.ytMusicApiKey,
      'X-YouTube-Client-Name': '67',
      'X-YouTube-Client-Version': '1.20250219.01.00',
      'X-Forwarded-For': ip,
      'X-Real-IP': ip,
    };

    try {
      debugPrint('[AudioPlayerService] Setting audio source: $streamUrl');
      await _player.open(media_kit.Media(streamUrl, httpHeaders: headers), play: true);
      debugPrint('[AudioPlayerService] Playback started');

      _durationController.add(track.duration);

      // Prefetch next track in background
      _prefetchNext();

      // Listen for completion - use completed stream instead of completion
      _player.stream.completed.listen((completed) {
        if (completed) {
          debugPrint('[AudioPlayerService] Playback completed');
          if (!_userIntervened) {
            _handleNaturalEnd();
          }
        }
      });

      // Listen for playing state changes instead of status
      _player.stream.playing.listen((playing) {
        debugPrint('[AudioPlayerService] Player playing: $playing');
        notifyListeners();
      });

      // Listen for buffering state
      _player.stream.buffering.listen((buffering) {
        debugPrint('[AudioPlayerService] Player buffering: $buffering');
        notifyListeners();
      });

      // Fetch and setup SponsorBlock segments for YouTube tracks
      if (_skipSegmentsEnabled && track.source == 'youtube') {
        _loadSponsorSegments(track.id);
      }
    } catch (e, st) {
      debugPrint('[AudioPlayerService] media_kit play failed: $e\n$st');
      rethrow;
    }

    notifyListeners();
  }

  /// Load SponsorBlock segments for a video and setup auto-skip
  Future<void> _loadSponsorSegments(String videoId) async {
    try {
      final segments = await _sponsorBlock.getSegments(videoId);
      _currentSegments = segments;
      debugPrint('[AudioPlayerService] Loaded ${segments.length} SponsorBlock segments for $videoId');
      
      // Setup segment skip timer
      _setupSegmentSkipTimer();
    } catch (e) {
      debugPrint('[AudioPlayerService] SponsorBlock error: $e');
    }
  }

  /// Setup timer to skip sponsored segments
  void _setupSegmentSkipTimer() {
    _segmentSkipTimer?.cancel();
    
    if (_currentSegments.isEmpty) return;
    
    // Check current position against segments periodically
    _segmentSkipTimer = Timer.periodic(const Duration(milliseconds: 500), (timer) {
      if (!_skipSegmentsEnabled || _currentSegments.isEmpty || !isPlaying) {
        timer.cancel();
        return;
      }
      
      final currentPos = position.inMilliseconds.toDouble();
      
      for (final segment in _currentSegments) {
        final startMs = (segment.startTime * 1000).round();
        final endMs = (segment.endTime * 1000).round();
        
        if (currentPos >= startMs && currentPos < endMs) {
          // We're in a sponsored segment - skip to end
          debugPrint('[AudioPlayerService] Skipping SponsorBlock segment: ${segment.type} at ${segment.startTime}s-${segment.endTime}s');
          seekTo(Duration(milliseconds: endMs));
          break;
        }
      }
    });
  }

  /// Toggle SponsorBlock segment skipping
  void setSkipSegmentsEnabled(bool enabled) {
    _skipSegmentsEnabled = enabled;
    if (!enabled) {
      _segmentSkipTimer?.cancel();
    } else if (_currentSegments.isNotEmpty) {
      _setupSegmentSkipTimer();
    }
  }

  /// Alias for [playTrack] for API compatibility.
  Future<void> playNow(Track track, {List<Track>? context}) async {
    await playTrack(track);
  }

  /// Play the next song in the queue.
  Future<void> playNext() async {
    _stopAutoSkipTimer();
    _userIntervened = false;

    if (_queue.isEmpty) {
      await _recordCurrentPlay(completedPlay: true);
      _currentTrack = null;
      await _player.stop();
      notifyListeners();
      return;
    }

    final next = _queue.removeAt(0);
    notifyListeners();

    // Prefetch the track AFTER next while playing current
    if (_queue.isNotEmpty) {
      final afterNext = _queue.first;
      unawaited(
        extractor.resolveStreamUrl(afterNext).catchError((e) {
          debugPrint('[AudioPlayerService] prefetch after-next failed: $e');
          return '';
        }),
      );
    }

    await playTrack(next);
  }

  /// Restart the current track (previous behavior).
  Future<void> playPrevious() async {
    if (_currentTrack != null) {
      await playTrack(_currentTrack!);
    }
  }

  Future<void> togglePlayPause() async {
    if (isPlaying) {
      await pause();
    } else {
      await _player.play();
    }
    notifyListeners();
  }

  Future<void> pause() async {
    await _player.pause();
    notifyListeners();
  }

  /// Manual skip per spec: delete temp file immediately, play next right away,
  /// NO 3-second wait, do NOT trigger auto-skip.
  Future<void> skipCurrent() async {
    _userIntervened = true;
    _stopAutoSkipTimer();

    // Record the skip in history
    await _recordCurrentPlay(completedPlay: false);

    // Stop current playback
    await _player.stop();

    await playNext();
  }

  Future<void> seekTo(Duration position) async {
    await _player.seek(position);
  }

  //--------------------------------------------------------------------------
  // Auto-skip (3-second countdown on natural end)
  //--------------------------------------------------------------------------

  void _handleNaturalEnd() {
    // Mark completed play in history.
    _recordCurrentPlay(completedPlay: true);

    // Start the 3-second countdown
    _userIntervened = false;
    _startAutoSkipTimer();
  }

  void _startAutoSkipTimer() {
    _stopAutoSkipTimer();
    _autoSkipTimer = Timer(const Duration(seconds: 3), () {
      _autoSkipTimer = null;
      _userIntervened = false;
      _deleteCurrentTempAndPlayNext();
    });
  }

  void _stopAutoSkipTimer() {
    _autoSkipTimer?.cancel();
    _autoSkipTimer = null;
  }

  Future<void> _deleteCurrentTempAndPlayNext() async {
    // TempFileManager no longer used for streaming playback; no temp files to delete.
    await playNext();
  }

  //--------------------------------------------------------------------------
  // History recording
  //--------------------------------------------------------------------------

  Future<void> _recordCurrentPlay({required bool completedPlay}) async {
    final track = _currentTrack;
    if (track == null) return;
    final dur = duration.inMilliseconds;
    final pos = position.inMilliseconds;
    final percent = dur > 0 ? (pos / dur) * 100 : (completedPlay ? 100.0 : 0.0);
    await history.recordPlay(
      trackId: track.id,
      title: track.title,
      artist: track.artist,
      source: track.source,
      listenPercent: percent.clamp(0, 100),
      completedPlay: completedPlay,
    );
  }

  //--------------------------------------------------------------------------
  // Helpers / cleanup
  //--------------------------------------------------------------------------

  @override
  Future<void> dispose() async {
    _stopAutoSkipTimer();
    _segmentSkipTimer?.cancel();
    _sponsorBlock.dispose();
    await _player.dispose();
    super.dispose();
  }

  /// Set volume (0.0 to 1.0).
  Future<void> setVolume(double volume) async {
    await _player.setVolume(volume.clamp(0.0, 1.0));
  }

  /// Error stream for playback errors.
  Stream<String> get errorStream => _errorController.stream.map((e) => e.toString());
  final StreamController<Exception> _errorController = StreamController<Exception>.broadcast();

  /// Move a track within the queue.
  Future<void> moveTrackTo(int oldIndex, int newIndex) async {
    if (oldIndex < 0 || oldIndex >= _queue.length) return;
    if (newIndex < 0 || newIndex >= _queue.length) return;
    final track = _queue.removeAt(oldIndex);
    _queue.insert(newIndex, track);
    notifyListeners();
  }

  /// Get the next track in queue (without removing it).
  Track? get nextTrack {
    if (_queue.isEmpty) return null;
    return _queue.first;
  }

  /// Resume playback (alias for playCurrentTrack if paused).
  Future<void> resume() async {
    if (_currentTrack != null && !isPlaying) {
      await _player.play();
    }
  }

  /// Request a DJ transition to a track.
  Future<void> requestDjTransition(Track track, {TransitionType? transitionType}) async {
    await playTrack(track);
  }

  /// Stop playback.
  Future<void> stop() async {
    await _player.stop();
    _currentTrack = null;
    notifyListeners();
  }

  /// Set playback speed.
  Future<void> setSpeed(double speed) async {
    await _player.setRate(speed.clamp(0.5, 2.0));
  }

  /// Toggle shuffle mode.
  Future<void> toggleShuffle() async {
    // media_kit doesn't have built-in shuffle
    debugPrint('[AudioPlayerService] toggleShuffle - not implemented');
  }

  /// Cycle loop mode (off → one → all → off).
  Future<void> cycleRepeat() async {
    final modes = [media_kit.PlaylistMode.none, media_kit.PlaylistMode.single, media_kit.PlaylistMode.loop];
    final current = _playlistMode;
    final nextIndex = (modes.indexOf(current) + 1) % modes.length;
    final nextMode = modes[nextIndex];
    await _player.setPlaylistMode(nextMode);
    _playlistMode = nextMode;
    notifyListeners();
  }

  /// Test playback (not implemented on Linux).
  Future<void> playTestStream() async {
    debugPrint('[AudioPlayerService] playTestStream - not implemented');
  }

  /// Retry playback with exponential backoff and source fallback.
  Future<void> retry() async {
    if (_currentTrack != null) {
      await _playTrackWithRetry(_currentTrack!);
    }
  }

  /// Set crossfade duration.
  Future<void> setCrossfade(double seconds, [DjTransitionType? style]) async {
    // media_kit handles gapless via preload
    debugPrint('[AudioPlayerService] setCrossfade($seconds) - media_kit uses gapless');
  }

  /// Queue a track to play next (after current track).
  Future<void> queueNext(Track track) async {
    if (_currentTrack != null && _queue.isNotEmpty) {
      _queue.insert(1, track);
    } else {
      _queue.insert(0, track);
    }
    notifyListeners();
  }

  //--------------------------------------------------------------------------
  // Prefetching
  //--------------------------------------------------------------------------

  String? _prefetchedNextUrl;
  Track? _prefetchedNextTrack;

  /// Prefetch the next track's stream URL in background.
  void _prefetchNext() {
    if (_queue.isNotEmpty) {
      final nextTrack = _queue.first;
      if (_prefetchedNextTrack?.id != nextTrack.id) {
        _prefetchedNextTrack = nextTrack;
        unawaited(() async {
          try {
            final url = await extractor.resolveStreamUrl(nextTrack);
            if (_prefetchedNextTrack?.id == nextTrack.id) {
              _prefetchedNextUrl = url;
            }
          } catch (e) {
            debugPrint('[AudioPlayerService] prefetch failed: $e');
          }
        }());
      }
    }
  }

  //--------------------------------------------------------------------------
  // Retry logic
  //--------------------------------------------------------------------------

  /// Internal: play track with retry logic.
  Future<void> _playTrackWithRetry(Track track, {int attempt = 0}) async {
    try {
      await _playTrackInternal(track);
    } on Exception catch (e) {
      if (attempt < 2 && _isRetryableError(e)) {
        final delay = Duration(seconds: 1 << attempt); // 1s, 2s
        debugPrint('[AudioPlayerService] Retry attempt ${attempt + 1} after ${delay.inSeconds}s: $e');
        await Future.delayed(delay);
        // Extractor will automatically fall back to next source on next resolve
        await _playTrackWithRetry(track, attempt: attempt + 1);
      } else {
        rethrow;
      }
    }
  }

  bool _isRetryableError(Exception e) {
    final msg = e.toString().toLowerCase();
    return msg.contains('timeout') ||
           msg.contains('network') ||
           msg.contains('connection') ||
           msg.contains('403') ||
           msg.contains('410') ||
           msg.contains('404') ||
           msg.contains('stream probe') ||
           msg.contains('resolve failed') ||
           msg.contains('403');
  }
}

// Playback UI state enum.
enum PlaybackUiState {
  idle,
  loading,
  playing,
  paused,
  buffering,
  error;

  String get label {
    switch (this) {
      case PlaybackUiState.idle:
        return 'Idle';
      case PlaybackUiState.loading:
        return 'Loading';
      case PlaybackUiState.playing:
        return 'Playing';
      case PlaybackUiState.paused:
        return 'Paused';
      case PlaybackUiState.buffering:
        return 'Buffering';
      case PlaybackUiState.error:
        return 'Error';
    }
  }
}

/// Transition type for Smart DJ transitions.
enum TransitionType {
  cut,
  crossfade,
  quickBlend,
}

/// Processing state enum.
enum ProcessingState {
  idle,
  loading,
  buffering,
  ready,
  paused,
  completed,
}

/// Loop mode enum (mapping to media_kit PlaylistMode).
enum LoopMode {
  off,
  one,
  all,
}

/// Repeat mode enum (for API compatibility with UI).
enum RepeatMode {
  off,
  one,
  all,
}