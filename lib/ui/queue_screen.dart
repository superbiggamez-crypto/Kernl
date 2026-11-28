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
          body: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 18, 18, 0),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Queue',
                          style: TextStyle(
                            color: AppColors.text,
                            fontSize: 28,
                            fontWeight: FontWeight.w900,
                            letterSpacing: -0.8,
                          ),
                        ),
                      ),
                      if (queue.isNotEmpty)
                        PillButton(
                          label: 'CLEAR',
                          icon: Icons.delete_outline,
                          compact: true,
                          onPressed: player.clearQueue,
                        ),
                    ],
                  ),
                ),

                if (current != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 16, 18, 0),
                    child: KernlCard(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      child: Row(
                        children: [
                          TrackArtwork(
                            url: current.artworkUrl,
                            size: 46,
                            radius: 8,
                          ),
                          const SizedBox(width: 12),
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
                                    letterSpacing: 1.3,
                                  ),
                                ),
                                const SizedBox(height: 4),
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
                              player.isPlaying
                                  ? Icons.pause
                                  : Icons.play_arrow,
                              color: AppColors.green,
                            ),
                            onPressed: () => _toggle(context, player),
                          ),
                        ],
                      ),
                    ),
                  ),

                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 20, 18, 8),
                  child: Row(
                    children: [
                      const Text(
                        'UP NEXT',
                        style: TextStyle(
                          color: AppColors.muted,
                          fontSize: 11,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.3,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '${queue.length}',
                        style: const TextStyle(
                          color: AppColors.faint,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),

                Expanded(
                  child: queue.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(28),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: const [
                                Icon(Icons.queue_music,
                                    size: 62, color: AppColors.faint),
                                SizedBox(height: 12),
                                Text(
                                  'Nothing up next',
                                  style: TextStyle(
                                    color: AppColors.text,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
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
                          ),
                        )
                      : ReorderableListView.builder(
                          padding: const EdgeInsets.fromLTRB(10, 0, 10, 100),
                          itemCount: queue.length,
                          onReorderItem: (oldIndex, newIndex) =>
                              player.moveTrackTo(oldIndex, newIndex),
                          itemBuilder: (context, index) {
                            final track = queue[index];
                            final nextUp = index == 0;

                            return Card(
                              key: ValueKey('${track.source}|${track.id}'),
                              color: nextUp
                                  ? const Color(0x331ED760)
                                  : AppColors.surface,
                              elevation: 0,
                              margin: const EdgeInsets.symmetric(
                                  horizontal: 2, vertical: 4),
                              shape: RoundedRectangleBorder(
                                borderRadius:
                                    BorderRadius.circular(AppRadius.medium),
                              ),
                              child: ListTile(
                                minVerticalPadding: 10,
                                leading: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SizedBox(
                                      width: 18,
                                      child: Text(
                                        '${index + 1}',
                                        style: TextStyle(
                                          color: nextUp
                                              ? AppColors.green
                                              : AppColors.faint,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                    TrackArtwork(
                                      url: track.artworkUrl,
                                      size: 44,
                                      radius: 8,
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
                                    fontWeight: FontWeight.w700,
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
                                onTap: () =>
                                    _playFromHere(context, player, index),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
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
