import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/audio_player_service.dart';
import 'app_theme.dart';

/// Immersive now-playing screen. Artwork drives the background color, like
/// Spotify/YouTube Music/Deezer, while the controls stay dense and functional.
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Playback failed: $e'),
          backgroundColor: AppColors.danger,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<AudioPlayerService>(
      builder: (context, player, _) {
        final track = player.currentTrack;
        if (track == null) {
          return Scaffold(
            backgroundColor: AppColors.background,
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: const [
                  Icon(Icons.audiotrack, size: 76, color: AppColors.faint),
                  SizedBox(height: 16),
                  Text(
                    'Nothing playing yet',
                    style: TextStyle(
                      color: AppColors.text,
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  SizedBox(height: 8),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: 48),
                    child: Text(
                      'Find a song in Search or jump back in from Home.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppColors.faint, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        final next = player.nextTrack;
        return Scaffold(
          backgroundColor: AppColors.background,
          body: Stack(
            children: [
              _BlurredArtwork(url: track.artworkUrl),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color(0x99080808),
                      Color(0xCC080808),
                      AppColors.background,
                    ],
                    stops: [0.0, 0.55, 0.92],
                  ),
                ),
              ),
              SafeArea(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    return SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(24, 16, 24, 110),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: constraints.maxHeight - 126,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Row(
                              children: [
                                const Icon(Icons.graphic_eq,
                                    color: AppColors.green, size: 18),
                                const SizedBox(width: 8),
                                const Text(
                                  'NOW PLAYING',
                                  style: TextStyle(
                                    color: AppColors.muted,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: 1.6,
                                  ),
                                ),
                                const Spacer(),
                                SourceChip(source: track.source),
                              ],
                            ),
                            SizedBox(
                              height: constraints.maxHeight > 720 ? 32 : 18,
                            ),
                            Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(22),
                                boxShadow: const [
                                  BoxShadow(
                                    color: Color(0x99000000),
                                    blurRadius: 40,
                                    offset: Offset(0, 18),
                                  ),
                                ],
                              ),
                              child: TrackArtwork(
                                url: track.artworkUrl,
                                size: constraints.maxHeight > 720 ? 272 : 220,
                                radius: 22,
                              ),
                            ),
                            const SizedBox(height: 30),
                            SizedBox(
                              width: double.infinity,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    track.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: AppColors.text,
                                      fontSize: 24,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: -0.6,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    track.artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: AppColors.muted,
                                      fontSize: 15,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 24),
                            _ProgressBar(
                              player: player,
                              fallbackDuration: player.duration,
                              onSeek: (position) =>
                                  _run(() => player.seekTo(position)),
                            ),
                            const SizedBox(height: 20),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                              children: [
                                _ControlButton(
                                  icon: Icons.replay,
                                  tooltip: 'Restart',
                                  onPressed: player.playPrevious,
                                ),
                                _ControlButton(
                                  icon: player.isPlaying
                                      ? Icons.pause
                                      : Icons.play_arrow,
                                  tooltip:
                                      player.isPlaying ? 'Pause' : 'Play',
                                  isPrimary: true,
                                  onPressed: player.togglePlayPause,
                                ),
                                _ControlButton(
                                  icon: Icons.skip_next,
                                  tooltip: 'Next',
                                  onPressed: player.skipCurrent,
                                ),
                              ],
                            ),
                            const SizedBox(height: 30),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 12),
                              decoration: BoxDecoration(
                                color: const Color(0x22FFFFFF),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.queue_music,
                                      color: AppColors.green, size: 19),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          next == null
                                              ? 'Autoplay will find the next song'
                                              : 'Up next: ${next.title}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: AppColors.text,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        Text(
                                          next == null
                                              ? 'Queue is empty'
                                              : '${player.queue.length} song(s) queued',
                                          style: const TextStyle(
                                            color: AppColors.faint,
                                            fontSize: 10,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const Text(
                                    'AD-FREE',
                                    style: TextStyle(
                                      color: AppColors.green,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 1,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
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
}

class _BlurredArtwork extends StatelessWidget {
  final String? url;

  const _BlurredArtwork({required this.url});

  @override
  Widget build(BuildContext context) {
    if (url == null || url!.isEmpty) {
      return const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xFF145C36), AppColors.background],
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
          ),
        ),
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        Image.network(
          url!,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => const DecoratedBox(
            decoration: BoxDecoration(color: AppColors.surface),
          ),
        ),
        BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 70, sigmaY: 70),
          child: const DecoratedBox(
            decoration: BoxDecoration(color: Color(0x66000000)),
          ),
        ),
      ],
    );
  }
}

class _ControlButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final bool isPrimary;
  final Future<void> Function() onPressed;

  const _ControlButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.isPrimary = false,
  });

  @override
  Widget build(BuildContext context) {
    final size = isPrimary ? 72.0 : 54.0;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: () => unawaited(onPressed()),
        borderRadius: BorderRadius.circular(999),
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: isPrimary ? AppColors.green : const Color(0x33FFFFFF),
            shape: BoxShape.circle,
          ),
          child: Icon(
            icon,
            color: isPrimary ? Colors.black : AppColors.text,
            size: isPrimary ? 34 : 26,
          ),
        ),
      ),
    );
  }
}

class _ProgressBar extends StatefulWidget {
  final AudioPlayerService player;
  final Duration fallbackDuration;
  final Future<void> Function(Duration position) onSeek;

  const _ProgressBar({
    required this.player,
    required this.fallbackDuration,
    required this.onSeek,
  });

  @override
  State<_ProgressBar> createState() => _ProgressBarState();
}

class _ProgressBarState extends State<_ProgressBar> {
  Duration? _scrub;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Duration>(
      stream: widget.player.positionStream,
      initialData: Duration.zero,
      builder: (context, snapshot) {
        final duration = widget.fallbackDuration;
        final maxMs = duration.inMilliseconds > 0
            ? duration.inMilliseconds.toDouble()
            : 1.0;
        final position = _scrub ?? snapshot.data ?? Duration.zero;
        final value = position.inMilliseconds.toDouble().clamp(0.0, maxMs);

        return Column(
          children: [
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: AppColors.green,
                inactiveTrackColor: const Color(0x66FFFFFF),
                thumbColor: AppColors.green,
                overlayColor: const Color(0x331ED760),
                thumbShape:
                    const RoundSliderThumbShape(enabledThumbRadius: 7),
                overlayShape:
                    const RoundSliderOverlayShape(overlayRadius: 16),
              ),
              child: Slider(
                min: 0,
                max: maxMs,
                value: value,
                onChanged: (v) {
                  setState(
                    () => _scrub = Duration(milliseconds: v.toInt()),
                  );
                },
                onChangeEnd: (v) {
                  setState(() => _scrub = null);
                  unawaited(widget.onSeek(Duration(milliseconds: v.toInt())));
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(_format(position),
                      style: const TextStyle(
                          color: AppColors.muted, fontSize: 11)),
                  Text(_format(duration),
                      style: const TextStyle(
                          color: AppColors.muted, fontSize: 11)),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  String _format(Duration d) {
    final minutes = d.inMinutes;
    final seconds = d.inSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }
}
