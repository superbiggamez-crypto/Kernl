import 'package:flutter/material.dart';

/// Spotify-inspired palette used across Kernl.
abstract final class AppColors {
  static const Color background = Color(0xFF080808);
  static const Color surface = Color(0xFF121212);
  static const Color surfaceLight = Color(0xFF1F1F1F);
  static const Color green = Color(0xFF1DB954);
  static const Color greenDark = Color(0xFF1ED760);
  static const Color text = Colors.white;
  static const Color muted = Color(0xFFB3B3B3);
  static const Color faint = Color(0xFF727272);
  static const Color danger = Color(0xFFF44336);
}

/// Circular/rounded artwork with a safe placeholder.
class TrackArtwork extends StatelessWidget {
  final String? url;
  final double size;
  final double radius;

  const TrackArtwork({
    super.key,
    required this.url,
    this.size = 48,
    this.radius = 8,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: (url == null || url!.isEmpty)
          ? Container(
              width: size,
              height: size,
              color: AppColors.surfaceLight,
              child: Icon(Icons.music_note, size: size * 0.45,
                  color: AppColors.muted),
            )
          : Image.network(
              url!,
              width: size,
              height: size,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => Container(
                width: size,
                height: size,
                color: AppColors.surfaceLight,
                child: Icon(Icons.music_note, size: size * 0.45,
                    color: AppColors.muted),
              ),
            ),
    );
  }
}

/// Small SOURCE pill shown on result/queue rows.
class SourceChip extends StatelessWidget {
  final String source;

  const SourceChip({super.key, required this.source});

  @override
  Widget build(BuildContext context) {
    final isYouTube = source == 'youtube';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: isYouTube ? const Color(0x33FF0000) : const Color(0x33FF5500),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        isYouTube ? 'YT MUSIC' : 'SOUNDCLOUD',
        style: TextStyle(
          color: isYouTube ? const Color(0xFFFF8A80) : const Color(0xFFFFAB91),
          fontSize: 9,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.6,
        ),
      ),
    );
  }
}
