import 'dart:async';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:provider/provider.dart';

import '../services/audio_player_service.dart';
import '../ui/queue_screen.dart';

/// Now Playing screen — real track data bound to just_audio.
///
/// - REAL progress bar (positionStream + durationStream)
/// - Play/Pause, Previous, Skip (manual skip = immediate, no auto-skip)
/// - Queue button → QueueScreen
/// - Shows "✨ Suggested" badge when the current track is a Smart DJ pick
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration?>? _durationSub;
  StreamSubscription<PlayerState>? _stateSub;

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bind();
  }

  void _bind() {
    final player = context.read<AudioPlayerService>();
    _positionSub?.cancel();
    _durationSub?.cancel();
    _stateSub?.cancel();
    _position = player.position;
    _duration = player.duration;

    _positionSub = player.positionStream.listen((p) {
      if (mounted) setState(() => _position = p);
    });
    _durationSub = player.durationStream.listen((d) {
      if (mounted) setState(() => _duration = d ?? Duration.zero);
    });
    _stateSub = player.playerStateStream.listen((_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Playback failed: $e'), backgroundColor: Colors.red),
      );
    }
  }

  @override
  void dispose() {
    _positionSub?.cancel();
    _durationSub?.cancel();
    _stateSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Consumer<AudioPlayerService>(
        builder: (context, player, child) {
          final track = player.currentTrack;
          if (track == null) {
            return _emptyState();
          }

          return Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      const SizedBox(height: 40),
                      // Artwork
                      ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: track.artworkUrl != null
                            ? Image.network(track.artworkUrl!,
                                width: 260, height: 260, fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => _artPlaceholder())
                            : _artPlaceholder(),
                      ),
                      const SizedBox(height: 24),
                      SmartDJBadge(isSuggested: track.isSuggested),
                      const SizedBox(height: 8),
                      Text(track.title,
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 24,
                              fontWeight: FontWeight.bold),
                          textAlign: TextAlign.center,
                          maxLines: 2),
                      const SizedBox(height: 6),
                      Text(track.artist,
                          style: const TextStyle(color: Colors.grey, fontSize: 16),
                          textAlign: TextAlign.center),
                      const SizedBox(height: 4),
                      Text(track.source.toUpperCase(),
                          style: const TextStyle(
                              color: Colors.blueAccent,
                              fontSize: 12,
                              fontWeight: FontWeight.w600)),
                      const SizedBox(height: 32),

                      // Progress bar — REAL position/duration
                      _ProgressBar(
                        position: _position,
                        duration: _duration,
                        onSeek: (p) => _run(() => player.seekTo(p)),
                      ),
                      const SizedBox(height: 20),

                      // Auto-skip countdown indicator
                      if (player.isAutoSkipCountdownActive)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: Colors.blueAccent.withOpacity(0.15),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: Colors.blueAccent.withOpacity(0.5)),
                          ),
                          child: const Text(
                            'Auto-playing next in 3s — skip or pause to stop',
                            style: TextStyle(color: Colors.blueAccent, fontSize: 12),
                          ),
                        ),
                      const SizedBox(height: 30),

                      // Controls
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.skip_previous, size: 34, color: Colors.white),
                            onPressed: () => _run(player.playPrevious),
                            tooltip: 'Previous',
                          ),
                          const SizedBox(width: 16),
                          IconButton(
                            icon: Icon(
                              player.isPlaying ? Icons.pause : Icons.play_arrow,
                              size: 44,
                              color: Colors.white,
                            ),
                            onPressed: () => _run(player.togglePlayPause),
                            tooltip: player.isPlaying ? 'Pause' : 'Play',
                          ),
                          const SizedBox(width: 16),
                          IconButton(
                            icon: const Icon(Icons.skip_next, size: 34, color: Colors.white),
                            onPressed: () => _run(player.skipCurrent),
                            tooltip: 'Skip (immediate)',
                          ),
                        ],
                      ),
                      const SizedBox(height: 40),

                      // Queue button
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.queue_music, color: Colors.blueAccent),
                          label: const Text('Queue',
                              style: TextStyle(color: Colors.blueAccent)),
                          onPressed: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(builder: (_) => const QueueScreen()),
                            );
                          },
                          style: OutlinedButton.styleFrom(
                            side: const BorderSide(color: Colors.blueAccent),
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _artPlaceholder() => Container(
        width: 260,
        height: 260,
        color: const Color(0xFF1A1A1A),
        child: const Icon(Icons.music_note, size: 80, color: Colors.grey),
      );

  Widget _emptyState() => const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.music_off, size: 64, color: Colors.grey),
            SizedBox(height: 16),
            Text('No track playing',
                style: TextStyle(color: Colors.white, fontSize: 20)),
            SizedBox(height: 8),
            Text('Search for a song and tap to add it to your queue.',
                style: TextStyle(color: Colors.grey),
                textAlign: TextAlign.center),
          ],
        ),
      );
}

class SmartDJBadge extends StatelessWidget {
  final bool isSuggested;
  const SmartDJBadge({super.key, required this.isSuggested});

  @override
  Widget build(BuildContext context) {
    if (!isSuggested) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.blueAccent.withOpacity(0.15),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.blueAccent.withOpacity(0.5)),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.auto_awesome, size: 14, color: Colors.blueAccent),
          SizedBox(width: 6),
          Text('✨ Suggested',
              style: TextStyle(color: Colors.blueAccent, fontSize: 12, fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }
}

class _ProgressBar extends StatelessWidget {
  final Duration position;
  final Duration duration;
  final ValueSetter<Duration> onSeek;

  const _ProgressBar({
    required this.position,
    required this.duration,
    required this.onSeek,
  });

  @override
  Widget build(BuildContext context) {
    final double progress =
        duration.inMilliseconds > 0
            ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
            : 0.0;

    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(_format(position), style: const TextStyle(color: Colors.grey, fontSize: 12)),
            Text(_format(duration), style: const TextStyle(color: Colors.grey, fontSize: 12)),
          ],
        ),
        const SizedBox(height: 8),
        GestureDetector(
          onHorizontalDragUpdate: (details) {
            // Seek proportionally to drag position (simplified: use delta).
            final delta = Duration(milliseconds: details.delta.dx.round());
            onSeek(position + delta);
          },
          child: Stack(
            children: [
              Container(
                height: 5,
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.2),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: progress,
                child: Container(
                  height: 5,
                  decoration: BoxDecoration(
                    color: Colors.blueAccent,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _format(Duration d) {
    final seconds = d.inSeconds.remainder(60);
    final minutes = d.inMinutes.remainder(60);
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }
}
