// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/audio_player_service.dart';
import '../app_theme.dart';

/// Thin Spotify-style progress bar. Position updates are already throttled by
/// the player service; while the user drags, incoming positions are ignored so
/// the thumb never fights the stream.
class SeekBar extends StatefulWidget {
  final AudioPlayerService player;
  final Future<void> Function(Duration position) onSeek;

  const SeekBar({
    super.key,
    required this.player,
    required this.onSeek,
  });

  @override
  State<SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<SeekBar> {
  double? _dragValue;
  bool _dragging = false;

  String _clock(Duration value) {
    final total = value.inSeconds < 0 ? 0 : value.inSeconds;
    return '${total ~/ 60}:${(total % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Duration>(
      stream: widget.player.positionStream,
      initialData: widget.player.position,
      builder: (context, snapshot) {
        final duration = widget.player.duration;
        final totalMs = duration.inMilliseconds > 0
            ? duration.inMilliseconds.toDouble()
            : 1.0;
        final live = (snapshot.data ?? Duration.zero).inMilliseconds.toDouble();
        final value = (_dragValue ?? live).clamp(0.0, totalMs);
        final fraction = (value / totalMs).clamp(0.0, 1.0);

        return Column(
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragDown: (_) {},
              onHorizontalDragStart: (details) {
                HapticFeedback.selectionClick();
                setState(() {
                  _dragging = true;
                  _dragValue = fraction * totalMs;
                });
              },
              onHorizontalDragUpdate: (details) {
                if (!_dragging) return;
                final width = context.size?.width ?? 1;
                final next =
                    (_dragValue ?? 0) + details.delta.dx / width * totalMs;
                setState(() => _dragValue = next.clamp(0.0, totalMs));
              },
              onHorizontalDragEnd: (_) async {
                if (!_dragging) return;
                final target =
                    Duration(milliseconds: (_dragValue ?? 0).round());
                setState(() {
                  _dragging = false;
                  _dragValue = null;
                });
                await widget.onSeek(target);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: SizedBox(
                  height: 14,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      return Stack(
                        alignment: Alignment.centerLeft,
                        children: [
                          Container(
                            height: 4,
                            width: constraints.maxWidth,
                            decoration: BoxDecoration(
                              color: const Color(0xFF4D4D4D),
                              borderRadius: BorderRadius.circular(999),
                            ),
                          ),
                          Container(
                            height: 4,
                            width: constraints.maxWidth * fraction,
                            decoration: BoxDecoration(
                              color: AppColors.text,
                              borderRadius: BorderRadius.circular(999),
                            ),
                          ),
                          if (_dragging)
                            Positioned(
                              left: constraints.maxWidth * fraction - 6,
                              child: Container(
                                width: 12,
                                height: 12,
                                decoration: const BoxDecoration(
                                  color: AppColors.text,
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(_clock(Duration(milliseconds: value.round())),
                      style: AppFont.caption),
                  Text(
                      '-${_clock(duration - Duration(milliseconds: value.round()))}',
                      style: AppFont.caption),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
