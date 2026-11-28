import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/audio_player_service.dart';
import 'app_theme.dart';

/// Queue screen with drag-to-reorder and "play from here" behavior.
class QueueScreen extends StatelessWidget {
  const QueueScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<AudioPlayerService>(
      builder: (context, player, _) {
        final queue = player.queue;
        final current = player.currentTrack;

        return Scaffold(
          backgroundColor: AppColors.background,
          appBar: AppBar(
            title: const Text('Queue'),
            actions: [
              if (queue.isNotEmpty)
                TextButton(
                  onPressed: player.clearQueue,
                  child: const Text(
                    'CLEAR',
                    style: TextStyle(
                      color: AppColors.muted,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
            ],
          ),
          body: Column(
            children: [
              if (current != null)
                Container(
                  margin: const EdgeInsets.fromLTRB(14, 12, 14, 4),
                  padding: const EdgeInsets.symmetric(
                      horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceLight,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      TrackArtwork(
                        url: current.artworkUrl,
                        size: 44,
                        radius: 7,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'NOW PLAYING',
                              style: TextStyle(
                                color: AppColors.green,
                                fontSize: 9,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 1,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              current.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AppColors.text,
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: Icon(
                          player.isPlaying ? Icons.pause : Icons.play_arrow,
                          color: AppColors.green,
                        ),
                        onPressed: () => _toggle(context, player),
                      ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                child: Row(
                  children: [
                    const Text(
                      'UP NEXT',
                      style: TextStyle(
                        color: AppColors.muted,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '${queue.length}',
                      style: const TextStyle(
                        color: AppColors.faint,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: queue.isEmpty
                    ? const Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.queue_music,
                                size: 64, color: AppColors.faint),
                            SizedBox(height: 12),
                            Text(
                              'Nothing up next',
                              style: TextStyle(
                                color: AppColors.text,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            SizedBox(height: 6),
                            Text(
                              'Tap a song while music is playing to add it here.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  color: AppColors.faint, fontSize: 12),
                            ),
                          ],
                        ),
                      )
                    : ReorderableListView.builder(
                        padding: const EdgeInsets.only(bottom: 90),
                        itemCount: queue.length,
                        onReorderItem: (oldIndex, newIndex) =>
                            player.moveTrackTo(oldIndex, newIndex),
                        itemBuilder: (context, index) {
                          final track = queue[index];
                          final nextUp = index == 0;

                          return Card(
                            key: ValueKey('${track.source}|${track.id}'),
                            color: nextUp
                                ? const Color(0x331DB954)
                                : AppColors.surface,
                            margin: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 4),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: ListTile(
                              leading: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SizedBox(
                                    width: 20,
                                    child: Text(
                                      '${index + 1}',
                                      style: TextStyle(
                                        color: nextUp
                                            ? AppColors.green
                                            : AppColors.faint,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  TrackArtwork(
                                    url: track.artworkUrl,
                                    size: 44,
                                    radius: 7,
                                  ),
                                ],
                              ),
                              title: Text(
                                track.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AppColors.text,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Row(
                                children: [
                                  if (nextUp)
                                    const Text(
                                      'NEXT  ',
                                      style: TextStyle(
                                        color: AppColors.green,
                                        fontSize: 9,
                                        fontWeight: FontWeight.w900,
                                      ),
                                    ),
                                  Expanded(
                                    child: Text(
                                      track.artist,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: AppColors.muted,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  SourceChip(source: track.source),
                                ],
                              ),
                              trailing: IconButton(
                                icon: const Icon(Icons.close,
                                    color: AppColors.faint, size: 18),
                                tooltip: 'Remove',
                                onPressed: () =>
                                    player.removeFromQueue(track),
                              ),
                              onTap: () => _playFromHere(context, player, index),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _playFromHere(
    BuildContext context,
    AudioPlayerService player,
    int index,
  ) async {
    try {
      await player.playQueueItemAt(index);
    } catch (e) {
      if (!context.mounted) return;
      _showError(context, e);
    }
  }

  Future<void> _toggle(BuildContext context, AudioPlayerService player) async {
    try {
      await player.togglePlayPause();
    } catch (e) {
      if (!context.mounted) return;
      _showError(context, e);
    }
  }

  void _showError(BuildContext context, Object e) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Playback failed: $e'),
        backgroundColor: AppColors.danger,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}
