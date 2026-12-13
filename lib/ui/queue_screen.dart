// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/track.dart';
import '../services/audio_player_service.dart' show AudioPlayerService, PlaybackUiState;
import 'app_theme.dart';
import 'widgets/artwork.dart';

class QueueScreen extends StatelessWidget {
  final VoidCallback? onOpenPlayer;

  const QueueScreen({super.key, this.onOpenPlayer});

  @override
  Widget build(BuildContext context) {
    return Consumer<AudioPlayerService>(
      builder: (context, player, _) {
        final current = player.currentTrack;
        final queue = player.queue;

        return Scaffold(
          backgroundColor: AppColors.background,
          body: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.keyboard_arrow_down, size: 28),
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                      const Expanded(
                        child: Text(
                          'Queue',
                          style: TextStyle(
                            fontFamily: AppFont.family,
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: AppColors.text,
                          ),
                        ),
                      ),
                      if (current != null)
                        IconButton(
                          tooltip: 'Now playing',
                          icon: const Icon(Icons.play_circle_outline),
                          onPressed:
                              onOpenPlayer ?? () => Navigator.of(context).pop(),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: CustomScrollView(
                    key: const PageStorageKey<String>('queue_scroll'),
                    slivers: [
                      if (current != null)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                            child: PressableCard(
                              color: AppColors.surface,
                              onTap: onOpenPlayer,
                              child: Row(
                                children: [
                                  CachedArtwork(
                                    url: current.artworkUrl,
                                    size: 48,
                                    radius: AppRadius.small,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          player.uiState.label,
                                          style: AppFont.eyebrow.copyWith(
                                            color: player.uiState ==
                                                    PlaybackUiState.error
                                                ? AppColors.danger
                                                : AppColors.green,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          current.displayTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppFont.rowTitle.copyWith(
                                            color: AppColors.green,
                                          ),
                                        ),
                                        Text(
                                          current.displayArtist,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppFont.caption,
                                        ),
                                      ],
                                    ),
                                  ),
                                  const Icon(
                                    Icons.equalizer,
                                    color: AppColors.green,
                                    size: 20,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      const SectionTitle(
                        title: 'Next in queue',
                        padding: EdgeInsets.fromLTRB(16, 22, 16, 8),
                      ),
                      if (queue.isEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 24,
                            ),
                            child: Container(
                              padding: const EdgeInsets.all(20),
                              decoration: BoxDecoration(
                                color: AppColors.surface,
                                borderRadius:
                                    BorderRadius.circular(AppRadius.card),
                              ),
                              child: const Row(
                                children: [
                                  Icon(
                                    Icons.queue_music,
                                    color: AppColors.tertiaryText,
                                  ),
                                  SizedBox(width: 12),
                                  Expanded(
                                    child: Text(
                                      'Nothing up next. Autoplay will find a song when this one ends.',
                                      style: AppFont.caption,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        )
                      else
                        SliverReorderableList(
                          itemCount: queue.length,
                          onReorder: (oldIndex, newIndex) {
                            HapticFeedback.selectionClick();
                            player.moveTrackTo(oldIndex, newIndex);
                          },
                          itemBuilder: (context, index) {
                            final track = queue[index];
                            return _QueueRow(
                              key: ValueKey<String>(
                                  '${track.source}|${track.id}'),
                              track: track,
                              index: index,
                              onPlay: () {
                                HapticFeedback.lightImpact();
                                unawaited(player.playQueueItemAt(index));
                              },
                              onRemove: () {
                                HapticFeedback.lightImpact();
                                player.removeFromQueue(track);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content:
                                        Text('Removed ${track.displayTitle}'),
                                    behavior: SnackBarBehavior.floating,
                                  ),
                                );
                              },
                            );
                          },
                        ),
                      const SliverToBoxAdapter(child: SizedBox(height: 110)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _QueueRow extends StatelessWidget {
  final Track track;
  final int index;
  final VoidCallback onPlay;
  final VoidCallback onRemove;

  const _QueueRow({
    super.key,
    required this.track,
    required this.index,
    required this.onPlay,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      // A separate key is required because the outer item is the reorder key.
      key: ValueKey<String>('dismiss_${track.source}|${track.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Dismissible(
        key: ValueKey<String>('swipe_${track.source}|${track.id}'),
        direction: DismissDirection.endToStart,
        background: Container(
          alignment: Alignment.centerRight,
          padding: const EdgeInsets.only(right: 20),
          color: AppColors.danger,
          child: const Icon(Icons.delete_outline, color: Colors.white),
        ),
        onDismissed: (_) => onRemove(),
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.drag_handle,
                color: AppColors.tertiaryText,
                size: 18,
              ),
              const SizedBox(width: 6),
              CachedArtwork(
                url: track.artworkUrl,
                size: 44,
                radius: AppRadius.small,
              ),
            ],
          ),
          title: Text(
            track.displayTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppFont.rowTitle,
          ),
          subtitle: Text(
            'Song • ${track.displayArtist}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppFont.caption,
          ),
          trailing: track.isSuggested
              ? const Padding(
                  padding: EdgeInsets.only(right: 8),
                  child: Text(
                    '✨ Suggested',
                    style: TextStyle(
                      fontFamily: AppFont.family,
                      fontSize: 9,
                      color: AppColors.green,
                    ),
                  ),
                )
              : IconButton(
                  icon: const Icon(
                    Icons.close,
                    size: 18,
                    color: AppColors.tertiaryText,
                  ),
                  onPressed: onRemove,
                ),
          onTap: onPlay,
          splashColor: Colors.transparent,
        ),
      ),
    );
  }
}
