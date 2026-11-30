// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart' hide RepeatMode;
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/playback_queue.dart';
import '../models/track.dart';
import '../services/audio_player_service.dart';
import '../services/dj/dj_controller.dart';
import '../services/extractor_service.dart';
import '../services/features/share_service.dart';
import '../services/playlist_storage.dart';
import 'app_theme.dart';
import 'widgets/busy_retry_banner.dart';
import 'widgets/features/voiceover_actions.dart';
import 'widgets/artwork.dart';
import 'widgets/dj_caption.dart';
import 'widgets/seek_bar.dart';

/// Full-screen now-playing surface. Opened by tapping the mini-player, and
/// dismissed by swiping down or tapping the chevron.
class PlayerScreen extends StatelessWidget {
  final VoidCallback onOpenQueue;
  final ValueChanged<Track> onOpenVideo;
  final ValueChanged<Track> onOpenArtist;

  const PlayerScreen({
    super.key,
    required this.onOpenQueue,
    required this.onOpenVideo,
    required this.onOpenArtist,
  });

  @override
  Widget build(BuildContext context) {
    return Consumer<AudioPlayerService>(
      builder: (context, player, _) {
        final track = player.currentTrack;
        if (track == null) {
          return Scaffold(
            backgroundColor: AppColors.background,
            body: SafeArea(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const EmptyState(
                      icon: Icons.music_note_outlined,
                      title: 'Nothing playing',
                      message: 'Find something in Search to start listening.',
                    ),
                    GreenButton(
                      label: 'Close',
                      icon: Icons.expand_more,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return FutureBuilder<Color>(
          future: ArtworkPalette.instance.colorFor(track.artworkUrl),
          initialData: AppColors.highlight,
          builder: (context, palette) {
            final base = palette.data ?? AppColors.highlight;
            final tint = ArtworkPalette.instance.tint(base, 0.62);
            final hsl = HSLColor.fromColor(base);
            final deep = hsl
                .withHue((hsl.hue + 12) % 360)
                .withSaturation(0.52)
                .withLightness(0.16)
                .toColor();
            final glow = hsl
                .withHue((hsl.hue + 34) % 360)
                .withSaturation(0.68)
                .withLightness(0.42)
                .toColor();
            return AnimatedContainer(
              duration: AppMotion.normal,
              curve: AppMotion.ease,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [deep, tint, AppColors.background],
                  stops: const [0, 0.46, 1],
                ),
              ),
              child: Stack(
                children: [
                  Positioned(
                    top: -140,
                    left: -90,
                    right: -90,
                    child: IgnorePointer(
                      child: Container(
                        height: 340,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: RadialGradient(
                            colors: [
                              glow.withOpacity(0.34),
                              Colors.transparent,
                            ],
                            stops: const [0, 0.72],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Scaffold(
                    backgroundColor: Colors.transparent,
                    resizeToAvoidBottomInset: false,
                    body: GestureDetector(
                      onVerticalDragEnd: (details) {
                        final velocity = details.primaryVelocity ?? 0;
                        if (velocity > 420) Navigator.of(context).pop();
                      },
                      child: SafeArea(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: Column(
                            children: [
                              _topBar(context, player),
                              Expanded(
                                child: _artwork(context, player, track),
                              ),
                              _metadata(context, track),
                              Consumer<DjController>(
                                builder: (context, dj, _) {
                                  if (!dj.isOn) return const SizedBox.shrink();
                                  return Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            color: AppColors.green
                                                .withOpacity(0.22),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                          child: Text(
                                            dj.reason.isEmpty
                                                ? '· Kernl DJ'
                                                : '· Kernl DJ · ${dj.reason}',
                                            style: AppFont.caption.copyWith(
                                              color: AppColors.green,
                                              fontSize: 11,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                              const DjCaption(),
                              const SizedBox(height: 6),
                              _status(context, player),
                              if ((player.playbackError ?? '')
                                  .toLowerCase()
                                  .contains('busy'))
                                BusyRetryBanner(
                                  extractor: context.read<ExtractorService>(),
                                ),
                              SeekBar(
                                player: player,
                                onSeek: (position) => player.seekTo(position),
                              ),
                              KernlVoiceOverActions(
                                isPlaying: player.isPlaying,
                                label:
                                    '${track.displayTitle} playback controls',
                                onPlayPause: () =>
                                    unawaited(player.togglePlayPause()),
                                onNext: () => unawaited(player.skipCurrent()),
                                onOpenQueue: onOpenQueue,
                                child: _controls(player),
                              ),
                              const SizedBox(height: 28),
                              _bottomRow(context, player, track),
                              const SizedBox(height: 10),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _topBar(BuildContext context, AudioPlayerService player) {
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 8),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.keyboard_arrow_down, size: 30),
            onPressed: () => Navigator.of(context).pop(),
          ),
          Expanded(
            child: Column(
              children: [
                Text(
                  'FROM QUEUE',
                  style: AppFont.eyebrow.copyWith(fontSize: 9),
                ),
                const SizedBox(height: 2),
                Text(
                  'Up next: ${player.nextTrack?.displayTitle ?? 'autoplay'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: AppFont.family,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.text,
                  ),
                ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            color: AppColors.highlight,
            icon: const Icon(Icons.more_vert),
            onSelected: (value) {
              HapticFeedback.selectionClick();
              if (value == 'queue') onOpenQueue.call();
              if (value == 'clear') player.clearQueue();
              if (value == 'sleep') _showSleepTimerPicker(context, player);
            },
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'queue', child: Text('Go to queue')),
              PopupMenuItem(value: 'sleep', child: Text('Sleep timer')),
              PopupMenuItem(value: 'clear', child: Text('Clear up next')),
            ],
          ),
        ],
      ),
    );
  }

  void _showSleepTimerPicker(
    BuildContext context,
    AudioPlayerService player,
  ) {
    final messenger = ScaffoldMessenger.of(context);
    const options = <(String, Duration)>[
      ('15 minutes', Duration(minutes: 15)),
      ('30 minutes', Duration(minutes: 30)),
      ('45 minutes', Duration(minutes: 45)),
      ('1 hour', Duration(hours: 1)),
    ];

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.highlight,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text('Sleep timer', style: AppFont.title),
            ),
            for (final (label, duration) in options)
              ListTile(
                leading: const Icon(Icons.timer_outlined),
                title: Text(label),
                onTap: () {
                  Navigator.of(context).pop();
                  unawaited(player.startSleepTimer(duration));
                  messenger.showSnackBar(
                    SnackBar(content: Text('Sleep timer set for $label.')),
                  );
                },
              ),
            ListTile(
              leading: const Icon(Icons.timer_off_outlined),
              title: const Text('Cancel sleep timer'),
              onTap: () {
                Navigator.of(context).pop();
                unawaited(player.cancelSleepTimer());
                messenger.showSnackBar(
                  const SnackBar(content: Text('Sleep timer cancelled.')),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _artwork(
      BuildContext context, AudioPlayerService player, Track track) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.maxWidth.clamp(180.0, 360.0);
        return Center(
          child: GestureDetector(
            onHorizontalDragEnd: (details) {
              final velocity = details.primaryVelocity ?? 0;
              if (velocity < -280) {
                HapticFeedback.lightImpact();
                unawaited(player.skipCurrent());
              } else if (velocity > 280) {
                HapticFeedback.lightImpact();
                unawaited(player.playPrevious());
              }
            },
            child: AnimatedSwitcher(
              duration: AppMotion.normal,
              switchInCurve: AppMotion.ease,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadius.medium),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withOpacity(0.45),
                      blurRadius: 36,
                      offset: const Offset(0, 18),
                    ),
                  ],
                ),
                child: CachedArtwork(
                  key: ValueKey<String>('${track.source}|${track.id}'),
                  url: track.artworkUrl,
                  size: size,
                  radius: AppRadius.medium,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _metadata(BuildContext context, Track track) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                track.displayTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: AppFont.family,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                  color: AppColors.text,
                ),
              ),
              const SizedBox(height: 3),
              GestureDetector(
                onTap: track.source == 'youtube'
                    ? () => onOpenArtist(track)
                    : null,
                child: Text(
                  track.displayArtist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppFont.subtitle.copyWith(
                    color: track.source == 'youtube'
                        ? AppColors.green
                        : AppColors.secondaryText,
                  ),
                ),
              ),
            ],
          ),
        ),
        _LikeButton(track: track),
      ],
    );
  }

  Widget _status(BuildContext context, AudioPlayerService player) {
    final state = player.uiState;
    if (state == PlaybackUiState.loading ||
        state == PlaybackUiState.buffering) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                valueColor: AlwaysStoppedAnimation<Color>(AppColors.green),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              state == PlaybackUiState.loading
                  ? 'Loading audio…'
                  : 'Buffering…',
              style: AppFont.caption,
            ),
          ],
        ),
      );
    }
    if (state == PlaybackUiState.error) {
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: AppColors.danger.withOpacity(0.16),
          borderRadius: BorderRadius.circular(AppRadius.small),
        ),
        child: Row(
          children: [
            const Icon(Icons.error_outline, size: 16, color: AppColors.danger),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                player.playbackError ?? 'Playback failed.',
                maxLines: 2,
                style: AppFont.caption.copyWith(color: AppColors.danger),
              ),
            ),
            TextButton(
              onPressed: () => unawaited(player.retry()),
              child: const Text('Retry'),
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Text(
        state.label,
        style: AppFont.eyebrow.copyWith(
          color: state == PlaybackUiState.playing
              ? AppColors.green
              : AppColors.secondaryText,
        ),
      ),
    );
  }

  Widget _controls(AudioPlayerService player) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _controlIcon(
            icon: Icons.shuffle,
            active: player.shuffleOn,
            onPressed: () {
              HapticFeedback.selectionClick();
              player.toggleShuffle();
            },
          ),
          _controlIcon(
            icon: Icons.skip_previous,
            active: false,
            large: true,
            onPressed: () {
              HapticFeedback.lightImpact();
              unawaited(player.playPrevious());
            },
          ),
          _primaryControl(player),
          _controlIcon(
            icon: Icons.skip_next,
            active: false,
            large: true,
            onPressed: () {
              HapticFeedback.lightImpact();
              unawaited(player.skipCurrent());
            },
          ),
          _RepeatControl(player: player),
        ],
      ),
    );
  }

  Widget _primaryControl(AudioPlayerService player) {
    final state = player.uiState;
    if (state == PlaybackUiState.loading ||
        state == PlaybackUiState.buffering) {
      return const SizedBox(
        width: 64,
        height: 64,
        child: Center(
          child: CircularProgressIndicator(
            strokeWidth: 3,
            valueColor: AlwaysStoppedAnimation<Color>(AppColors.green),
          ),
        ),
      );
    }
    if (state == PlaybackUiState.error) {
      return Container(
        width: 64,
        height: 64,
        decoration: const BoxDecoration(
          color: Colors.white,
          shape: BoxShape.circle,
        ),
        child: IconButton(
          icon: const Icon(Icons.refresh, color: Colors.black, size: 30),
          tooltip: 'Retry',
          onPressed: () {
            HapticFeedback.mediumImpact();
            unawaited(player.retry());
          },
        ),
      );
    }
    return Container(
      width: 64,
      height: 64,
      decoration: const BoxDecoration(
        color: Colors.white,
        shape: BoxShape.circle,
      ),
      child: IconButton(
        icon: Icon(
          player.isPlaying ? Icons.pause : Icons.play_arrow,
          color: Colors.black,
          size: 30,
        ),
        onPressed: () {
          HapticFeedback.mediumImpact();
          unawaited(player.togglePlayPause());
        },
      ),
    );
  }

  Widget _controlIcon({
    required IconData icon,
    required bool active,
    required VoidCallback onPressed,
    bool large = false,
  }) {
    return IconButton(
      icon: Icon(
        icon,
        size: large ? 32 : 22,
        color: active ? AppColors.green : AppColors.text,
      ),
      onPressed: onPressed,
    );
  }

  Widget _bottomRow(
    BuildContext context,
    AudioPlayerService player,
    Track track,
  ) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        IconButton(
          tooltip: 'Audio output',
          icon: const Icon(Icons.devices_other_outlined, size: 20),
          onPressed: () {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Audio output is controlled by iOS.'),
                behavior: SnackBarBehavior.floating,
              ),
            );
          },
        ),
        if (track.source == 'youtube')
          IconButton(
            tooltip: 'Watch video',
            icon: const Icon(Icons.video_call_outlined, size: 20),
            onPressed: () {
              HapticFeedback.lightImpact();
              Navigator.of(context).pop();
              onOpenVideo.call(track);
            },
          ),
        IconButton(
          tooltip: 'Share',
          icon: const Icon(Icons.share_outlined, size: 20),
          onPressed: () {
            HapticFeedback.selectionClick();
            unawaited(
              ShareService.instance.shareTrack(
                track.displayTitle,
                track.displayArtist,
              ),
            );
          },
        ),
        IconButton(
          tooltip: 'Queue',
          icon: const Icon(Icons.queue_music, size: 22),
          onPressed: onOpenQueue,
        ),
      ],
    );
  }
}

class _LikeButton extends StatefulWidget {
  final Track track;

  const _LikeButton({required this.track});

  @override
  State<_LikeButton> createState() => _LikeButtonState();
}

class _LikeButtonState extends State<_LikeButton> {
  bool? _liked;
  bool _updating = false;
  int _loadGeneration = 0;
  late PlaylistStorage _storage;

  @override
  void initState() {
    super.initState();
    _storage = context.read<PlaylistStorage>();
    _storage.addListener(_onStorageChanged);
    _loadLikeStatus();
  }

  @override
  void dispose() {
    _storage.removeListener(_onStorageChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _LikeButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.track.source != widget.track.source ||
        oldWidget.track.id != widget.track.id) {
      _liked = null;
      _loadLikeStatus();
    }
  }

  void _onStorageChanged() {
    if (!mounted) return;
    setState(() => _liked = null);
    unawaited(_loadLikeStatus());
  }

  Future<void> _loadLikeStatus() async {
    final generation = ++_loadGeneration;
    try {
      final liked = await _storage.isLiked(widget.track);
      if (!mounted || generation != _loadGeneration) return;
      setState(() => _liked = liked);
    } catch (error, stackTrace) {
      if (!mounted || generation != _loadGeneration) return;
      debugPrint('Could not load liked state: $error\n$stackTrace');
      setState(() => _liked = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not load liked songs.')),
      );
    }
  }

  Future<void> _toggleLiked() async {
    final wasLiked = _liked;
    if (wasLiked == null || _updating) return;
    final liked = !wasLiked;
    setState(() {
      _liked = liked;
      _updating = true;
    });

    try {
      await _storage.setLiked(widget.track, liked);
    } catch (error, stackTrace) {
      debugPrint('Could not update liked state: $error\n$stackTrace');
      if (mounted) {
        setState(() => _liked = wasLiked);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not update liked songs.')),
        );
      }
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final liked = _liked ?? false;
    return IconButton(
      tooltip: liked ? 'Remove from Liked Songs' : 'Like',
      icon: _updating || _liked == null
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(
              liked ? Icons.favorite : Icons.favorite_border,
              color: liked ? AppColors.green : AppColors.secondaryText,
            ),
      onPressed: _liked == null || _updating
          ? null
          : () {
              HapticFeedback.lightImpact();
              unawaited(_toggleLiked());
            },
    );
  }
}

class _RepeatControl extends StatelessWidget {
  final AudioPlayerService player;

  const _RepeatControl({required this.player});

  @override
  Widget build(BuildContext context) {
    final active = player.repeatMode != RepeatMode.off;
    return Stack(
      alignment: Alignment.center,
      children: [
        IconButton(
          icon: Icon(
            Icons.repeat,
            size: 22,
            color: active ? AppColors.green : AppColors.text,
          ),
          onPressed: () {
            HapticFeedback.selectionClick();
            player.cycleRepeat();
          },
        ),
        if (player.repeatMode == RepeatMode.one)
          Positioned(
            bottom: 4,
            child: Container(
              width: 4,
              height: 4,
              decoration: const BoxDecoration(
                color: AppColors.green,
                shape: BoxShape.circle,
              ),
            ),
          ),
      ],
    );
  }
}
