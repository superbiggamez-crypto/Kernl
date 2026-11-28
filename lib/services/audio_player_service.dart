import 'dart:async';

import 'package:audio_service/audio_service.dart' show MediaItem;
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../models/playback_queue.dart';
import '../models/track.dart';
import 'extractor_service.dart';
import 'history_manager.dart';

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
      onError: (_) {
        if (_supposedToBePlaying && !_recovering && !_transitioning) {
          unawaited(_recoverFromStreamError());
        }
      },
    );
    _positionSubscription = _player.positionStream.listen(_onRawPosition);
    _sequenceSubscription = _player.sequenceStateStream.listen(_onSequenceState);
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
  bool _recovering = false;
  bool _currentPlayRecorded = false;
  bool _resumeAfterInterruption = false;
  int _recoveryAttempts = 0;

  final StreamController<String> _errorController =
      StreamController<String>.broadcast();
  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  DateTime _lastPositionPublish = DateTime.fromMillisecondsSinceEpoch(0);

  StreamSubscription<PlayerState>? _stateSubscription;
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
  }) async {
    final generation = ++_playGeneration;
    final intent = ++_intentGeneration;

    _transitioning = true;
    _recovering = false;
    _currentPlayRecorded = false;
    _recoveryAttempts = 0;
    _supposedToBePlaying = shouldPlay;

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
      url = await _resolveForPlay(track, generation, intent);
    } catch (_) {
      if (_stillValid(generation, intent)) {
        _transitioning = false;
        _emitError('"${track.displayTitle}" is unavailable. Skipping.');
        await playNext();
      } else {
        _releaseStaleTransition(generation, intent);
      }
      return;
    }
    if (!_stillValid(generation, intent)) {
      _releaseStaleTransition(generation, intent);
      return;
    }

    final upcoming = await _resolveUpcoming(generation, intent, limit: 2);
    if (!_stillValid(generation, intent)) {
      _releaseStaleTransition(generation, intent);
      return;
    }

    await _installPlaylist(
      track: track,
      currentUrl: url,
      upcoming: upcoming,
      generation: generation,
      intent: intent,
      initialPosition: initialPosition,
      shouldPlay: shouldPlay,
    );
  }

  Future<String> _resolveForPlay(
    Track track,
    int generation,
    int intent,
  ) async {
    try {
      return await extractor.resolveStreamUrl(track);
    } catch (_) {
      if (!_stillValid(generation, intent)) rethrow;
      extractor.invalidateStreamUrl(track);
      return extractor.resolveStreamUrl(track, forceRefresh: true);
    }
  }

  Future<List<_ResolvedTrack>> _resolveUpcoming(
    int generation,
    int intent, {
    required int limit,
  }) async {
    final candidates = _queue.items.take(limit).toList();
    final resolved = await Future.wait(
      candidates.map((track) async {
        try {
          return _ResolvedTrack(track, await extractor.resolveStreamUrl(track));
        } catch (_) {
          return null;
        }
      }),
    );
    if (!_stillValid(generation, intent)) return const <_ResolvedTrack>[];
    return resolved.whereType<_ResolvedTrack>().toList();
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

    if (initialPosition != null && initialPosition > Duration.zero) {
      await _player.seek(initialPosition);
      if (!_stillValid(generation, intent)) {
        _releaseStaleTransition(generation, intent);
        return;
      }
    }

    if (shouldPlay) {
      await session.setActive(true);
      if (!_stillValid(generation, intent)) {
        _releaseStaleTransition(generation, intent);
        return;
      }
      await _player.play();
    }

    if (!_stillValid(generation, intent)) {
      _releaseStaleTransition(generation, intent);
      return;
    }
    _transitioning = false;
    _supposedToBePlaying = shouldPlay;
    notifyListeners();
    unawaited(_prefetchMore());
  }

  Future<void> _rebuildPlaylistPreservingPosition() async {
    final track = _currentTrack;
    if (track == null) return;
    final generation = _playGeneration;
    final intent = _intentGeneration;
    final resumeAt = position;
    final wasPlaying = _player.playing || _supposedToBePlaying;

    try {
      final url = await extractor.resolveStreamUrl(track);
      if (!_stillValid(generation, intent)) return;
      final upcoming = await _resolveUpcoming(generation, intent, limit: 2);
      if (!_stillValid(generation, intent)) return;
      await _installPlaylist(
        track: track,
        currentUrl: url,
        upcoming: upcoming,
        generation: generation,
        intent: intent,
        initialPosition: resumeAt,
        shouldPlay: wasPlaying,
      );
    } catch (_) {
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
      } catch (_) {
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
    } catch (e) {
      if (intent == _intentGeneration) {
        _supposedToBePlaying = false;
        _emitError('Could not resume playback: $e');
      }
    }
  }

  /// Explicit resume used when the video player closes. Unlike toggle, this
  /// can never accidentally pause the song again.
  Future<void> resumeFromVideo() async {
    if (_currentTrack != null && !_player.playing) await togglePlayPause();
  }

  Future<void> pause() async {
    _intentGeneration++;
    _supposedToBePlaying = false;
    _recovering = false;
    _resumeAfterInterruption = false;
    await _player.pause();
    notifyListeners();
  }

  Future<void> skipCurrent() async {
    if (_repeatMode == RepeatMode.one) {
      await seekTo(Duration.zero);
      return;
    }
    await _recordCurrentPlay(completedPlay: false);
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

  void _onRawPosition(Duration position) =>
      _publishPosition(position);

  void _publishPosition(Duration position, {bool force = false}) {
    if (_positionController.isClosed) return;
    final now = DateTime.now();
    if (!force &&
        position != Duration.zero &&
        now.difference(_lastPositionPublish) < const Duration(milliseconds: 200)) {
      return;
    }
    _lastPositionPublish = now;
    _positionController.add(position);
  }

  void _onPlayerState(PlayerState state) {
    notifyListeners();
    if (state.processingState == ProcessingState.completed) {
      unawaited(_handleNaturalEnd());
    }
  }

  Future<void> _handleNaturalEnd() async {
    if (_transitioning || _recovering) return;
    await _recordCurrentPlay(completedPlay: true);
    if (_repeatMode == RepeatMode.one && _currentTrack != null) {
      await seekTo(Duration.zero);
      if (_supposedToBePlaying) {
        await session.setActive(true);
        await _player.play();
      }
      return;
    }
    await playNext();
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
    if (index > 0 && _queue.length >= index) {
      _queue.takeFirst(index);
    }
    _pushPrevious(previous);
    _playlistIndex = index;
    _currentTrack = _playlistTracks[index];
    _currentPlayRecorded = false;
    _recoveryAttempts = 0;
    notifyListeners();
    unawaited(_prefetchMore());
  }

  Future<void> _prefetchMore() async {
    final next = _queue.items.take(3).toList();
    await Future.wait(next.map(extractor.prefetchStreamUrl));
    if (_playlist != null && _playlistIndex >= _playlistTracks.length - 2) {
      await _extendPlaylist();
    }
  }

  Future<void> _extendPlaylist() async {
    final playlist = _playlist;
    final generation = _playGeneration;
    final intent = _intentGeneration;
    if (playlist == null || !_stillValid(generation, intent)) return;

    final candidates = _queue.items
        .where((track) => !_playlistTracks.contains(track))
        .take(2)
        .toList();
    final resolved = await Future.wait(
      candidates.map((track) async {
        try {
          return _ResolvedTrack(track, await extractor.resolveStreamUrl(track));
        } catch (_) {
          return null;
        }
      }),
    );
    if (!_stillValid(generation, intent) || _playlist != playlist) return;
    for (final item in resolved.whereType<_ResolvedTrack>()) {
      playlist.add(_source(item.track, item.url));
      _playlistTracks.add(item.track);
    }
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
      if (_recoveryAttempts >= 1) {
        _emitError('"${track.displayTitle}" stopped. Moving to the next song.');
        await playNext();
        return;
      }
      _recoveryAttempts++;
      final resumeAt = position;
      extractor.invalidateStreamUrl(track);
      final url = await extractor
          .resolveStreamUrl(track, forceRefresh: true)
          .timeout(const Duration(seconds: 15));
      if (!_stillValid(generation, intent)) return;
      final upcoming = await _resolveUpcoming(generation, intent, limit: 2);
      if (!_stillValid(generation, intent)) return;
      await _installPlaylist(
        track: track,
        currentUrl: url,
        upcoming: upcoming,
        generation: generation,
        intent: intent,
        initialPosition: resumeAt,
        shouldPlay: true,
      );
    } catch (_) {
      if (_stillValid(generation, intent)) {
        _emitError('"${track.displayTitle}" could not be resumed. Moving on.');
        await playNext();
      }
    } finally {
      _recovering = false;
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

  AudioSource _source(Track track, String url) => AudioSource.uri(
        Uri.parse(url),
        headers: extractor.streamHeaders(track.source),
        tag: MediaItem(
          id: '${track.source}|${track.id}',
          title: track.displayTitle,
          artist: track.displayArtist,
          album: 'Kernl',
          artUri: Uri.tryParse(track.artworkUrl ?? ''),
          duration:
              track.duration > Duration.zero ? track.duration : null,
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

  void _emitError(String message) {
    if (!_errorController.isClosed) _errorController.add(message);
  }

  @override
  Future<void> dispose() async {
    _playGeneration++;
    _intentGeneration++;
    _supposedToBePlaying = false;
    await _stateSubscription?.cancel();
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
