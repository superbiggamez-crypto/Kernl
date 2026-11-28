import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart'
    show MediaItem;

import '../models/track.dart';
import '../services/discord_presence_service.dart';
import '../services/extractor_service.dart';
import '../services/history_manager.dart';
import '../services/temp_file_manager.dart';

/// Real playback engine built on just_audio, with the spec's auto-skip behavior.
///
/// FLOW:
///   1. Song starts → _userIntervened = false
///   2. Song plays → reaches end naturally (processingState.completed)
///   3. Start 3-second countdown timer
///   4. DURING COUNTDOWN:
///      → User taps Skip/Pause → _userIntervened = true → cancel timer → do NOT auto-play
///      → No user action when timer ends → delete temp file → auto-play next song
///
/// USER MANUAL SKIP:
///   → Delete current temp file immediately
///   → Play next song right away — NO 3-second wait
///   → Do NOT trigger auto-skip
class AudioPlayerService extends ChangeNotifier {
  AudioPlayerService({
    required this.extractor,
    required this.history,
    required this.tempFiles,
    required this.discord,
  }) {
    discord.bind(_snapshot);
  }

  final ExtractorService extractor;
  final HistoryManager history;
  final TempFileManager tempFiles;
  final DiscordPresenceService discord;

  final _player = AudioPlayer();
  final _queue = <Track>[];
  Track? _currentTrack;

  Timer? _autoSkipTimer;
  bool _userIntervened = false;

  /// Invalidates in-flight play requests when the user taps another song.
  int _playGeneration = 0;

  //--------------------------------------------------------------------------
  // Read-only state
  //--------------------------------------------------------------------------

  /// just_audio's real player state stream — do not fake completion events.
  Stream<PlayerState> get playerStateStream => _player.playerStateStream;
  Stream<Duration> get positionStream => _player.positionStream;
  Stream<Duration?> get durationStream => _player.durationStream;
  StreamSubscription<PlayerState>? _completionSubscription;

  bool get isPlaying => _player.playing;
  Track? get currentTrack => _currentTrack;
  List<Track> get queue => List.unmodifiable(_queue);
  Duration get position => _player.position;
  Duration get duration => _player.duration ?? Duration.zero;

  bool get isAutoSkipCountdownActive => _autoSkipTimer != null && !_userIntervened;

  PresenceSnapshot _snapshot() => PresenceSnapshot(
        track: _currentTrack,
        isPlaying: _player.playing,
        position: _player.position,
        duration: _player.duration ??
            _currentTrack?.duration ??
            Duration.zero,
      );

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

  /// Insert tracks at the FRONT (user songs always come first).
  void insertAtFront(List<Track> tracks) {
    _queue.insertAll(0, tracks);
    notifyListeners();
  }

  void removeFromQueue(Track track) {
    _queue.removeWhere((t) => t.id == track.id && t.source == track.source);
    notifyListeners();
  }

  void clearQueue() {
    _queue.clear();
    notifyListeners();
  }

  /// Move a queued track to a new position (used by drag-to-reorder UI).
  /// `newIndex` is already adjusted by Flutter's `onReorderItem` callback.
  void moveTrackTo(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _queue.length) return;

    var target = newIndex;
    if (target < 0) target = 0;
    if (target >= _queue.length) target = _queue.length - 1;
    if (target == oldIndex) return;

    final track = _queue.removeAt(oldIndex);
    _queue.insert(target, track);
    notifyListeners();
  }

  int get upcomingCount => _queue.length;

  //--------------------------------------------------------------------------
  // Playback
  //--------------------------------------------------------------------------

  /// Play [track] now and put it at the front of the play context.
  ///
  /// This is the Spotify/YouTube behavior: tapping a search result starts it
  /// immediately, with the remaining results queued after it. No duplicates.
  Future<void> playNow(Track track, {List<Track>? context}) async {
    final source = context ?? _queue;
    final remaining = source
        .where((t) => !(t.id == track.id && t.source == track.source))
        .toList();

    // The current song lives in _currentTrack; the queue is strictly UP NEXT.
    _queue
      ..clear()
      ..addAll(remaining);
    notifyListeners();

    await playTrack(track);
  }

  /// Play a specific track immediately.
  ///
  /// Resolves the REAL audio-only stream URL and lets just_audio stream it
  /// with HTTP range requests. No player UI, no ads, no full-file download
  /// wait, and the URL is never persisted.
  Future<void> playTrack(Track track) async {
    final generation = ++_playGeneration;

    _stopAutoSkipTimer();
    _userIntervened = false;

    // Cancel BEFORE stop(): stop() can emit a completed state which would
    // otherwise trigger the old track's auto-skip countdown on the new track.
    _completionSubscription?.cancel();
    _completionSubscription = null;

    _currentTrack = track;
    notifyListeners();

    // Stop any currently playing item and clean up any legacy temp file.
    await _player.stop();
    if (generation != _playGeneration) return;
    await tempFiles.deleteCurrentTempFile();
    if (generation != _playGeneration) return;

    String streamUrl;
    try {
      streamUrl = await extractor.resolveStreamUrl(track);
    } catch (e) {
      if (generation != _playGeneration) return;
      debugPrint('[AudioPlayerService] resolveStreamUrl failed: $e');
      rethrow;
    }
    if (generation != _playGeneration) return;

    try {
      await _player.setAudioSource(
        AudioSource.uri(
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
        ),
        preload: false,
      );
      if (generation != _playGeneration) return;
      await _player.play();
    } catch (e, st) {
      if (generation != _playGeneration) return;
      debugPrint('[AudioPlayerService] setAudioSource/play failed: $e\n$st');
      rethrow;
    }
    if (generation != _playGeneration) return;

    unawaited(discord.push());

    // Stream URL used ONCE — do not persist it.
    _attachCompletionListener();
    notifyListeners();
  }

  /// Play the next song in the queue.
  Future<void> playNext({bool recordCurrent = true}) async {
    _stopAutoSkipTimer();
    _userIntervened = false;

    if (_queue.isEmpty) {
      _playGeneration++;
      // Nothing left to play. Record natural completion unless the caller
      // already recorded this play (skip/natural-end paths).
      if (recordCurrent) {
        await _recordCurrentPlay(completedPlay: true);
      }
      _currentTrack = null;
      await _player.stop();
      unawaited(discord.push());
      notifyListeners();
      return;
    }

    final next = _queue.removeAt(0);
    notifyListeners();
    await playTrack(next);
  }

  /// Restart the current track (previous behavior).
  Future<void> playPrevious() async {
    if (_currentTrack != null) {
      await playTrack(_currentTrack!);
    }
  }

  Future<void> togglePlayPause() async {
    if (_player.playing) {
      await pause();
    } else {
      await _player.play();
      unawaited(discord.push());
      notifyListeners();
    }
  }

  Future<void> pause() async {
    await _player.pause();
    unawaited(discord.push());
    notifyListeners();
  }

  /// Manual skip per spec: delete temp file immediately, play next right away,
  /// NO 3-second wait, do NOT trigger auto-skip.
  Future<void> skipCurrent() async {
    _userIntervened = true;
    _stopAutoSkipTimer();

    // Record the skip (likely <30% → disliked) in history.
    await _recordCurrentPlay(completedPlay: false);

    // Delete current temp file immediately.
    await tempFiles.deleteCurrentTempFile();

    await playNext(recordCurrent: false);
  }

  Future<void> seekTo(Duration position) async {
    await _player.seek(position);
    unawaited(discord.push());
  }

  //--------------------------------------------------------------------------
  // Auto-skip (3-second countdown on natural end)
  //--------------------------------------------------------------------------

  void _attachCompletionListener() {
    _completionSubscription = _player.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed) {
        _handleNaturalEnd();
      }
    });
  }

  void _handleNaturalEnd() {
    // Mark completed play in history.
    _recordCurrentPlay(completedPlay: true);

    // Start the 3-second countdown (unless manually skipped).
    _userIntervened = false;
    _startAutoSkipTimer();
  }

  void _startAutoSkipTimer() {
    _stopAutoSkipTimer();
    _autoSkipTimer = Timer(const Duration(seconds: 3), () {
      // No user action during countdown → delete temp file → auto-play next.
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
    await tempFiles.deleteCurrentTempFile();
    await playNext(recordCurrent: false);
  }

  //--------------------------------------------------------------------------
  // History recording (real SharedPreferences JSON)
  //--------------------------------------------------------------------------

  Future<void> _recordCurrentPlay({required bool completedPlay}) async {
    final track = _currentTrack;
    if (track == null) return;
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
    );
  }

  //--------------------------------------------------------------------------
  // Helpers / cleanup
  //--------------------------------------------------------------------------

  /// Delete the current track's temp file without playing next.
  Future<void> deleteCurrentTempFile() => tempFiles.deleteCurrentTempFile();

  Future<void> clearAllTempFiles() => tempFiles.clearAllTempFiles();

  @override
  Future<void> dispose() async {
    _playGeneration++;
    _stopAutoSkipTimer();
    _completionSubscription?.cancel();
    await _player.dispose();
    super.dispose();
  }
}
