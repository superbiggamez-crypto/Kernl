import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/audio_player_service.dart';
import 'app_theme.dart';

/// Full now-playing screen: large artwork, real seek slider, transport
/// controls, and a preview of the next queued song.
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
            appBar: AppBar(title: const Text('Now Playing')),
            body: const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.audiotrack, size: 72, color: AppColors.faint),
                  SizedBox(height: 16),
                  Text(
                    'Nothing playing yet',
                    style: TextStyle(
                      color: AppColors.text,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  SizedBox(height: 8),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: 48),
                    child: Text(
                      'Search for a song and tap it to start playback.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppColors.faint, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        final duration = player.duration;
        final next = player.nextTrack;

        return Scaffold(
          backgroundColor: AppColors.background,
          appBar: AppBar(
            title: const Text('Now Playing'),
            centerTitle: true,
          ),
          body: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0xFF1DA85B),
                  Color(0xFF0E2C1C),
                  AppColors.background,
                ],
                stops: [0.0, 0.42, 0.78],
              ),
            ),
            child: SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 100),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    const SizedBox(height: 8),
                    SourceChip(source: track.source),
                    const SizedBox(height: 18),
                    TrackArtwork(
                      url: track.artworkUrl,
                      size: 260,
                      radius: 18,
                    ),
                    const SizedBox(height: 28),
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                track.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AppColors.text,
                                  fontSize: 22,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                track.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xFFD6D6D6),
                                  fontSize: 15,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 26),
                    _ProgressBar(
                      player: player,
                      fallbackDuration: duration,
                      onSeek: (position) => _run(() => player.seekTo(position)),
                    ),
                    const SizedBox(height: 22),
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
                          tooltip: player.isPlaying ? 'Pause' : 'Play',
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
                    const SizedBox(height: 28),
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
                              color: AppColors.green, size: 20),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  next == null
                                      ? 'No songs queued — autoplay will find more'
                                      : 'Next: ${next.title}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: AppColors.muted,
                                    fontSize: 12,
                                  ),
                                ),
                                if (next != null)
                                  Text(
                                    '+${player.queue.length - 1} more in queue',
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
                              color: AppColors.greenDark,
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.8,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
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
            color: isPrimary ? AppColors.green : const Color(0x22FFFFFF),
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
                inactiveTrackColor: const Color(0x55FFFFFF),
                thumbColor: AppColors.green,
                overlayColor: const Color(0x331DB954),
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
