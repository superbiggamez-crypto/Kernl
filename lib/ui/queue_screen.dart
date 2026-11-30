// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/track.dart';
import '../services/audio_player_service.dart';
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
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.keyboard_arrow_down, size: 28),
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Up next', style: AppFont.heading),
                            SizedBox(height: 2),
                            Text(
                              'Your listening session',
                              style: AppFont.caption,
                            ),
                          ],
                        ),
                      ),
                      if (current != null)
                        IconButton(
                          tooltip: 'Now playing',
                          style: IconButton.styleFrom(
                            backgroundColor: AppColors.highlight,
                          ),
                          icon: const Icon(Icons.equalizer_rounded),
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
                            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                            child: PressableCard(
                              color: const Color(0xFF1E3026),
                              radius: 16,
                              onTap: onOpenPlayer,
                              child: Row(
                                children: [
                                  CachedArtwork(
                                    url: current.artworkUrl,
                                    size: 58,
                                    radius: 10,
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'NOW PLAYING',
                                          style: AppFont.eyebrow.copyWith(
                                            color: AppColors.greenPressed,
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
                                    Icons.graphic_eq_rounded,
                                    color: AppColors.green,
                                    size: 20,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Next in queue',
                                  style: AppFont.title.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              Text(
                                '${queue.length} ${queue.length == 1 ? 'track' : 'tracks'}',
                                style: AppFont.caption,
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (queue.isNotEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                            child: Row(
                              children: [
                                _QueueAction(
                                  icon: player.shuffleOn
                                      ? Icons.shuffle_on_rounded
                                      : Icons.shuffle_rounded,
                                  label: player.shuffleOn
                                      ? 'Shuffle on'
                                      : 'Shuffle',
                                  active: player.shuffleOn,
                                  onTap: () {
                                    HapticFeedback.selectionClick();
                                    player.toggleShuffle();
                                  },
                                ),
                                const SizedBox(width: 8),
                                _QueueAction(
                                  icon: Icons.delete_sweep_outlined,
                                  label: 'Clear queue',
                                  onTap: () => unawaited(
                                    _confirmClearQueue(context, player),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (queue.isEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 28,
                            ),
                            child: Container(
                              width: double.infinity,
                              padding:
                                  const EdgeInsets.fromLTRB(22, 28, 22, 30),
                              decoration: BoxDecoration(
                                color: AppColors.surface,
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.06),
                                ),
                              ),
                              child: const Column(
                                children: [
                                  Icon(
                                    Icons.queue_music_rounded,
                                    size: 38,
                                    color: AppColors.tertiaryText,
                                  ),
                                  SizedBox(height: 12),
                                  Text(
                                    'Your queue is taking a breather',
                                    style: AppFont.rowTitle,
                                    textAlign: TextAlign.center,
                                  ),
                                  SizedBox(height: 6),
                                  Text(
                                    'Add tracks from Search or your Library '
                                    'and they’ll show up here.',
                                    style: AppFont.caption,
                                    textAlign: TextAlign.center,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        )
                      else
                        SliverReorderableList(
                          itemCount: queue.length,
                          onReorderItem: (oldIndex, newIndex) {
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

  Future<void> _confirmClearQueue(
    BuildContext context,
    AudioPlayerService player,
  ) async {
    final clear = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear your queue?'),
        content: const Text('This removes all tracks waiting to play.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep queue'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Clear queue'),
          ),
        ],
      ),
    );
    if (clear == true) player.clearQueue();
  }
}

class _QueueAction extends StatelessWidget {
  const _QueueAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return ActionChip(
      onPressed: onTap,
      avatar: Icon(
        icon,
        size: 16,
        color: active ? AppColors.green : AppColors.secondaryText,
      ),
      label: Text(label),
      backgroundColor: active ? const Color(0xFF20352A) : AppColors.highlight,
      side: BorderSide.none,
      labelStyle: AppFont.caption.copyWith(
        color: active ? AppColors.green : AppColors.secondaryText,
        fontWeight: FontWeight.w600,
      ),
      visualDensity: VisualDensity.compact,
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
