// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../services/audio_player_service.dart';
import '../../services/dj/dj_controller.dart';
import '../app_theme.dart';
import 'artwork.dart';

/// Persistent mini-player docked above the bottom navigation bar.
class MiniPlayer extends StatelessWidget {
  final VoidCallback onOpen;
  final Future<void> Function() onToggle;
  final Future<void> Function() onNext;
  final Future<void> Function() onPrevious;
  final VoidCallback? onLongPress;

  const MiniPlayer({
    super.key,
    required this.onOpen,
    required this.onToggle,
    required this.onNext,
    required this.onPrevious,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    return Consumer<AudioPlayerService>(
      builder: (context, player, _) {
        final track = player.currentTrack;
        if (track == null) return const SizedBox.shrink();

        return FutureBuilder<Color>(
          future: ArtworkPalette.instance.colorFor(track.artworkUrl),
          initialData: AppColors.highlight,
          builder: (context, palette) {
            final tint = ArtworkPalette.instance.tint(
              palette.data ?? AppColors.highlight,
              0.6,
            );
            return GestureDetector(
              onTap: onOpen,
              onLongPress: onLongPress,
              onHorizontalDragEnd: (details) {
                final velocity = details.primaryVelocity ?? 0;
                if (velocity < -250) {
                  HapticFeedback.lightImpact();
                  unawaited(onNext());
                } else if (velocity > 250) {
                  HapticFeedback.lightImpact();
                  unawaited(onPrevious());
                }
              },
              child: Container(
                height: 58,
                margin: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      tint,
                      Color.alphaBlend(
                        AppColors.highlight.withOpacity(0.55),
                        tint,
                      ),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(AppRadius.card),
                  border: Border.all(
                    color: Colors.white.withOpacity(0.08),
                    width: 0.5,
                  ),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withOpacity(0.28),
                      blurRadius: 18,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Stack(
                  children: [
                    Row(
                      children: [
                        const SizedBox(width: 8),
                        CachedArtwork(
                          url: track.artworkUrl,
                          size: 40,
                          radius: AppRadius.small - 1,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                track.displayTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontFamily: AppFont.family,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.text,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Consumer<DjController>(
                                builder: (context, dj, _) => Text(
                                  dj.isOn
                                      ? '${track.displayArtist} · Kernl DJ'
                                      : track.displayArtist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontFamily: AppFont.family,
                                    fontSize: 11,
                                    color: AppColors.secondaryText,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        _MiniControl(
                          player: player,
                          onToggle: onToggle,
                          onNext: onNext,
                        ),
                        const SizedBox(width: 2),
                      ],
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: _MiniProgress(player: player),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _MiniControl extends StatelessWidget {
  final AudioPlayerService player;
  final Future<void> Function() onToggle;
  final Future<void> Function() onNext;

  const _MiniControl({
    required this.player,
    required this.onToggle,
    required this.onNext,
  });

  @override
  Widget build(BuildContext context) {
    final state = player.uiState;
    if (state == PlaybackUiState.loading ||
        state == PlaybackUiState.buffering) {
      return const SizedBox(
        width: 34,
        height: 34,
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation<Color>(AppColors.text),
            ),
          ),
        ),
      );
    }
    if (state == PlaybackUiState.error) {
      return IconButton(
        icon: const Icon(Icons.refresh, color: AppColors.danger, size: 24),
        tooltip: 'Retry',
        onPressed: () {
          HapticFeedback.lightImpact();
          unawaited(player.retry());
        },
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          icon: Icon(
            player.isPlaying ? Icons.pause : Icons.play_arrow,
            color: AppColors.text,
            size: 26,
          ),
          tooltip: player.isPlaying ? 'Pause' : 'Play',
          onPressed: () {
            HapticFeedback.lightImpact();
            unawaited(onToggle());
          },
        ),
        IconButton(
          icon: const Icon(Icons.skip_next, color: AppColors.text, size: 24),
          tooltip: 'Skip to next track',
          onPressed: () {
            HapticFeedback.lightImpact();
            unawaited(onNext());
          },
        ),
      ],
    );
  }
}

class _MiniProgress extends StatelessWidget {
  final AudioPlayerService player;

  const _MiniProgress({required this.player});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Duration>(
      stream: player.positionStream,
      initialData: player.position,
      builder: (context, snapshot) {
        final total = player.duration.inMilliseconds;
        final played = (snapshot.data ?? Duration.zero).inMilliseconds;
        final fraction = total > 0 ? (played / total).clamp(0.0, 1.0) : 0.0;
        return ClipRRect(
          borderRadius: const BorderRadius.only(
            bottomLeft: Radius.circular(AppRadius.card),
            bottomRight: Radius.circular(AppRadius.card),
          ),
          child: SizedBox(
            height: 2,
            child: LinearProgressIndicator(
              value: fraction,
              backgroundColor: Colors.transparent,
              valueColor: const AlwaysStoppedAnimation(AppColors.text),
            ),
          ),
        );
      },
    );
  }
}
