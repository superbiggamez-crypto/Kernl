import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:just_audio/just_audio.dart' as ja;

import '../models/track.dart';
import 'audio_player_service.dart';
import 'extractor_service.dart';
import 'history_manager.dart';

/// One media session for every iOS external controller:
/// lock screen, Control Center, Bluetooth/steering-wheel buttons and CarPlay's
/// media interface.
///
/// The system sees a browsable queue (current song first, then Up Next) and
/// sends play/pause/skip/seek/search commands back into [AudioPlayerService].
class KernlAudioHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler {
  KernlAudioHandler({
    required this.player,
    required this.extractor,
    required this.history,
  }) {
    player.addListener(_syncMetadata);
    _stateSubscription = player.playerStateStream.listen(_onPlayerState);
    queueTitle.add('Kernl 2.0');
    _syncMetadata();
  }

  final AudioPlayerService player;
  final ExtractorService extractor;
  final HistoryManager history;

  StreamSubscription<ja.PlayerState>? _stateSubscription;
  ja.PlayerState? _lastState;

  //--------------------------------------------------------------------------
  // Metadata + state
  //--------------------------------------------------------------------------

  static String mediaId(Track track) => '${track.source}|${track.id}';

  MediaItem toMediaItem(Track track) => MediaItem(
        id: mediaId(track),
        title: track.title,
        artist: track.artist,
        album: 'Kernl 2.0',
        duration:
            track.duration.inMilliseconds > 0 ? track.duration : null,
        artUri: Uri.tryParse(track.artworkUrl ?? ''),
        playable: true,
      );

  void _syncMetadata() {
    final current = player.currentTrack;
    if (current != null) {
      mediaItem.add(toMediaItem(current));
    } else {
      mediaItem.add(null);
    }

    final browsable = <MediaItem>[
      if (current != null) toMediaItem(current),
      ...player.queue.map(toMediaItem),
    ];
    queue.add(browsable);
    _publishPlaybackState();
  }

  void _onPlayerState(ja.PlayerState state) {
    _lastState = state;
    _publishPlaybackState();
  }

  void _publishPlaybackState() {
    final processing = _mapProcessing(
      _lastState?.processingState ?? ja.ProcessingState.idle,
    );
    final playing = _lastState?.playing ?? false;

    playbackState.add(
      PlaybackState(
        processingState: processing,
        playing: playing,
        controls: [
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {MediaAction.seek},
        updatePosition: player.position,
        queueIndex: 0,
      ),
    );
  }

  AudioProcessingState _mapProcessing(ja.ProcessingState state) {
    switch (state) {
      case ja.ProcessingState.idle:
        return AudioProcessingState.idle;
      case ja.ProcessingState.loading:
        return AudioProcessingState.loading;
      case ja.ProcessingState.buffering:
        return AudioProcessingState.buffering;
      case ja.ProcessingState.ready:
        return AudioProcessingState.ready;
      case ja.ProcessingState.completed:
        return AudioProcessingState.completed;
    }
  }

  //--------------------------------------------------------------------------
  // Transport controls
  //--------------------------------------------------------------------------

  @override
  Future<void> play() async {
    if (player.currentTrack == null || player.isPlaying) return;
    await player.togglePlayPause();
  }

  @override
  Future<void> pause() async {
    if (!player.isPlaying) return;
    await player.pause();
  }

  @override
  Future<void> stop() async {
    await player.pause();
    await super.stop();
  }

  @override
  Future<void> skipToNext() => player.skipCurrent();

  @override
  Future<void> skipToPrevious() => player.playPrevious();

  @override
  Future<void> seek(Duration position) async {
    await player.seekTo(position);
    _publishPlaybackState();
  }

  @override
  Future<void> fastForward() =>
      seek(player.position + const Duration(seconds: 10));

  @override
  Future<void> rewind() =>
      seek(player.position - const Duration(seconds: 10));

  @override
  Future<void> skipToQueueItem(int index) async {
    if (index <= 0) {
      await play();
      return;
    }
    final targetIndex = index - 1; // queue[0] is exposed at index 1.
    if (targetIndex >= player.queue.length) return;
    final track = player.queue[targetIndex];
    await player.playNow(
      track,
      context: player.queue.skip(targetIndex + 1).toList(),
    );
  }

  //--------------------------------------------------------------------------
  // Browsable queue + voice search for external car media interfaces.
  //--------------------------------------------------------------------------

  @override
  Future<List<MediaItem>> getChildren(String parentMediaId,
      [Map<String, dynamic>? options]) async {
    if (parentMediaId == AudioService.browsableRootId) {
      final current = player.currentTrack;
      return <MediaItem>[
        if (current != null) toMediaItem(current),
        ...player.queue.map(toMediaItem),
      ];
    }
    if (parentMediaId == 'recent') return _recentItems();
    return const <MediaItem>[];
  }

  @override
  Future<MediaItem?> getMediaItem(String mediaId) async {
    final direct = _findLoadedTrack(mediaId);
    if (direct != null) return toMediaItem(direct);

    for (final entry in await history.getHistory()) {
      if (_idOf(entry.source, entry.id) == mediaId) {
        return MediaItem(
          id: mediaId,
          title: entry.title,
          artist: entry.artist,
          album: 'Kernl 2.0',
          artUri: Uri.tryParse(entry.artworkUrl ?? ''),
          duration: entry.durationSeconds > 0
              ? Duration(seconds: entry.durationSeconds)
              : null,
        );
      }
    }
    return null;
  }

  @override
  Future<void> playFromMediaId(String mediaId,
      [Map<String, dynamic>? extras]) async {
    final track = _findLoadedTrack(mediaId) ?? await _findHistoryTrack(mediaId);
    if (track == null) return;
    await player.playNow(
      track,
      context: player.queue.where((t) => t != track).toList(),
    );
  }

  @override
  Future<List<MediaItem>> search(String query,
      [Map<String, dynamic>? extras]) async {
    final results = await extractor.search(query, source: 'all');
    return results
        .where(extractor.isSongTrack)
        .take(30)
        .map(toMediaItem)
        .toList();
  }

  @override
  Future<void> playFromSearch(String query,
      [Map<String, dynamic>? extras]) async {
    final results = await extractor.search(query, source: 'all');
    final songs = results.where(extractor.isSongTrack).toList();
    if (songs.isEmpty) return;
    await player.playNow(songs.first, context: songs.skip(1).toList());
  }

  Future<List<MediaItem>> _recentItems() async {
    final items = <MediaItem>[];
    for (final entry in await history.getHistory()) {
      items.add(
        MediaItem(
          id: _idOf(entry.source, entry.id),
          title: entry.title,
          artist: entry.artist,
          album: 'Kernl 2.0',
          artUri: Uri.tryParse(entry.artworkUrl ?? ''),
          duration: entry.durationSeconds > 0
              ? Duration(seconds: entry.durationSeconds)
              : null,
        ),
      );
    }
    return items.take(30).toList();
  }

  Track? _findLoadedTrack(String mediaId) {
    final current = player.currentTrack;
    if (current != null && mediaId == KernlAudioHandler.mediaId(current)) {
      return current;
    }
    for (final track in player.queue) {
      if (mediaId == KernlAudioHandler.mediaId(track)) return track;
    }
    return null;
  }

  Future<Track?> _findHistoryTrack(String mediaId) async {
    for (final entry in await history.getHistory()) {
      if (_idOf(entry.source, entry.id) != mediaId) continue;
      return Track(
        id: entry.id,
        source: entry.source,
        title: entry.title,
        artist: entry.artist,
        artworkUrl: entry.artworkUrl,
        streamUrl: '',
        duration: entry.durationSeconds > 0
            ? Duration(seconds: entry.durationSeconds)
            : Duration.zero,
      );
    }
    return null;
  }

  static String _idOf(String source, String id) => '$source|$id';

  /// Call from the app's teardown if the handler is ever replaced manually.
  Future<void> close() async {
    await _stateSubscription?.cancel();
  }
}
