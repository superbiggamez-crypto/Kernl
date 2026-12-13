import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:just_audio/just_audio.dart' as ja hide ProcessingState;

import '../models/track.dart';
import 'audio_player_service.dart' as kernl;
import 'extractor_service.dart';
import 'history_manager.dart';

/// Bridges the player to iOS lock screen, Control Center, Bluetooth controls
/// and CarPlay's media template. Metadata and playback state stay in sync
/// because the service listens to the same ChangeNotifier as the Flutter UI.
class KernlAudioHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler {
  KernlAudioHandler({
    required this.player,
    required this.extractor,
    required this.history,
  }) {
    player.addListener(_sync);
    queueTitle.add('Kernl');
    _sync();
  }

  final kernl.AudioPlayerService player;
  final ExtractorService extractor;
  final HistoryManager history;

  static String mediaId(Track track) => '${track.source}|${track.id}';

  /// File path to the copied Kernl logo, used as lock-screen artwork when a
  /// track has no artwork. Populated at app startup in main.dart.
  static String? logoFilePath;

  bool _djCreditEnabled = false;

  /// Opt-in credit shown on lock screen / CarPlay. Default off; the real
  /// title and artist are always kept, only a suffix is appended.
  bool get djCreditEnabled => _djCreditEnabled;

  void setDjCredit(bool enabled) {
    if (_djCreditEnabled == enabled) return;
    _djCreditEnabled = enabled;
    _sync();
  }

  String _credit(String value) =>
      _djCreditEnabled ? '$value · Kernl DJ' : value;

  MediaItem toMediaItem(Track track) => MediaItem(
        id: mediaId(track),
        title: _credit(track.displayTitle),
        artist: _credit(track.displayArtist),
        album: 'Kernl',
        duration: track.duration > Duration.zero ? track.duration : null,
        artUri: track.artworkUrl != null && track.artworkUrl!.isNotEmpty
            ? Uri.tryParse(track.artworkUrl!)
            : logoFilePath != null
                ? Uri.file(logoFilePath!)
                : null,
        playable: true,
      );

  void _sync() {
    final current = player.currentTrack;
    mediaItem.add(current == null ? null : toMediaItem(current));
    queue.add(<MediaItem>[
      if (current != null) toMediaItem(current),
      ...player.queue.map(toMediaItem),
    ]);

    final state = player.uiState;
    // Real playback state: a failed tap must not make lock screen claim the
    // old song stopped if AVPlayer is still producing audio.
    final playing = player.isPlaying;
    playbackState.add(
      PlaybackState(
        processingState: state == kernl.PlaybackUiState.error
            ? AudioProcessingState.error
            : _map(player.processingState),
        playing: playing,
        controls: <MediaControl>[
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const <MediaAction>{MediaAction.seek},
        updatePosition: player.position,
        queueIndex: 0,
      ),
    );
  }

  AudioProcessingState _map(kernl.ProcessingState state) => switch (state) {
        kernl.ProcessingState.idle => AudioProcessingState.idle,
        kernl.ProcessingState.loading => AudioProcessingState.loading,
        kernl.ProcessingState.buffering => AudioProcessingState.buffering,
        kernl.ProcessingState.ready => AudioProcessingState.ready,
        kernl.ProcessingState.paused => AudioProcessingState.ready,
        kernl.ProcessingState.completed => AudioProcessingState.completed,
      };

  /// Detach from the player when the app shell is disposed.
  Future<void> close() async {
    player.removeListener(_sync);
  }

  @override
  Future<void> play() => player.resume();

  @override
  Future<void> pause() => player.pause();

  @override
  Future<void> stop() async {
    await player.stop();
    await super.stop();
  }

  @override
  Future<void> skipToNext() => player.skipCurrent();

  @override
  Future<void> skipToPrevious() => player.playPrevious();

  @override
  Future<void> seek(Duration position) => player.seekTo(position);

  @override
  Future<void> fastForward() =>
      player.seekTo(player.position + const Duration(seconds: 15));

  @override
  Future<void> rewind() =>
      player.seekTo(player.position - const Duration(seconds: 15));

  Future<void> changePlaybackPosition(Duration position) =>
      player.seekTo(position);

  Future<void> changePlaybackRate(double speed) =>
      player.setSpeed(speed.clamp(0.5, 2.0));

  Future<void> like() => _toggleLike(true);

  Future<void> dislike() => _toggleLike(false);

  Future<void> _toggleLike(bool liked) async {
    final track = player.currentTrack;
    if (track == null) return;
    await history.recordPlay(
      trackId: track.id,
      title: track.displayTitle,
      artist: track.displayArtist,
      source: track.source,
      listenPercent: liked ? 100.0 : 0.0,
      completedPlay: liked,
      artworkUrl: track.artworkUrl,
      durationSeconds: track.duration.inSeconds,
    );
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    if (index <= 0) return play();
    final target = index - 1;
    if (target < player.queue.length) await player.playQueueItemAt(target);
  }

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
    for (final track in <Track?>[player.currentTrack, ...player.queue]) {
      if (track != null && KernlAudioHandler.mediaId(track) == mediaId) {
        return toMediaItem(track);
      }
    }
    for (final entry in await history.getHistory()) {
      if ('${entry.source}|${entry.id}' == mediaId) {
        return MediaItem(
          id: mediaId,
          title: _credit(entry.title),
          artist: _credit(entry.artist),
          album: 'Kernl',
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
    Track? track;
    for (final candidate in <Track?>[player.currentTrack, ...player.queue]) {
      if (candidate != null &&
          KernlAudioHandler.mediaId(candidate) == mediaId) {
        track = candidate;
        break;
      }
    }
    track ??= await _historyTrack(mediaId);
    if (track != null) {
      await player.playNow(track,
          context: player.queue.where((t) => t != track).toList());
    }
  }

  @override
  Future<List<MediaItem>> search(String query,
      [Map<String, dynamic>? extras]) async {
    final results = await extractor.search(query);
    return results
        .where(extractor.isSongTrack)
        .take(30)
        .map(toMediaItem)
        .toList();
  }

  @override
  Future<void> playFromSearch(String query,
      [Map<String, dynamic>? extras]) async {
    final results = await extractor.search(query);
    final songs = results.where(extractor.isSongTrack).toList();
    if (songs.isNotEmpty) {
      await player.playNow(songs.first, context: songs.skip(1).toList());
    }
  }

  Future<List<MediaItem>> _recentItems() async {
    final items = <MediaItem>[];
    for (final entry in await history.getHistory()) {
      items.add(
        MediaItem(
          id: '${entry.source}|${entry.id}',
          title: _credit(entry.title),
          artist: _credit(entry.artist),
          album: 'Kernl',
          artUri: Uri.tryParse(entry.artworkUrl ?? ''),
          duration: entry.durationSeconds > 0
              ? Duration(seconds: entry.durationSeconds)
              : null,
        ),
      );
    }
    return items.take(30).toList();
  }

  Future<Track?> _historyTrack(String id) async {
    for (final entry in await history.getHistory()) {
      if ('${entry.source}|${entry.id}' != id) continue;
      return Track(
        id: entry.id,
        source: entry.source,
        title: entry.title,
        artist: entry.artist,
        artworkUrl: entry.artworkUrl,
        duration: Duration(seconds: entry.durationSeconds),
      );
    }
    return null;
  }
}
