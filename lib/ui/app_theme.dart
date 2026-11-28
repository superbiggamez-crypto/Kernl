import 'package:flutter/material.dart';

/// Design tokens inspired by Spotify, YouTube Music and Deezer:
/// near-black immersive surfaces, one functional accent, bold compact type,
/// pill/circle geometry and artwork as the main source of color.
abstract final class AppColors {
  static const Color background = Color(0xFF090909);
  static const Color surface = Color(0xFF141414);
  static const Color surfaceLight = Color(0xFF1F1F1F);
  static const Color surfaceRaised = Color(0xFF252525);
  static const Color green = Color(0xFF1ED760);
  static const Color greenDark = Color(0xFF1DB954);
  static const Color text = Colors.white;
  static const Color muted = Color(0xFFB3B3B3);
  static const Color faint = Color(0xFF747474);
  static const Color divider = Color(0xFF2A2A2A);
  static const Color danger = Color(0xFFF3727F);
  static const Color warning = Color(0xFFFFA42B);
  static const Color info = Color(0xFF539DF5);
}

abstract final class AppRadius {
  static const double small = 8;
  static const double medium = 14;
  static const double large = 20;
  static const double pill = 999;
}

class KernlCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color;
  final BoxBorder? border;
  final VoidCallback? onTap;

  const KernlCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.color,
    this.border,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final card = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadius.medium),
        border: border,
        boxShadow: const [
          BoxShadow(
            color: Color(0x33000000),
            blurRadius: 16,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: child,
    );

    if (onTap == null) return card;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.medium),
      child: card,
    );
  }
}

class SectionHeader extends StatelessWidget {
  final String title;
  final Widget? action;

  const SectionHeader({super.key, required this.title, this.action});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 20, 18, 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: const TextStyle(
                color: AppColors.text,
                fontSize: 18,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
              ),
            ),
          ),
          if (action != null) action!,
        ],
      ),
    );
  }
}

class PillButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool filled;
  final bool compact;

  const PillButton({
    super.key,
    required this.label,
    required this.icon,
    this.onPressed,
    this.filled = false,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: filled ? AppColors.green : AppColors.surfaceLight,
        foregroundColor: filled ? Colors.black : AppColors.text,
        disabledBackgroundColor: AppColors.surfaceLight,
        disabledForegroundColor: AppColors.faint,
        shape: const StadiumBorder(),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 12 : 16,
          vertical: compact ? 8 : 11,
        ),
      ),
      onPressed: onPressed,
      icon: Icon(icon, size: compact ? 15 : 17),
      label: Text(
        label,
        style: TextStyle(
          fontSize: compact ? 11 : 12,
          fontWeight: FontWeight.w800,
          letterSpacing: 1,
        ),
      ),
    );
  }
}

class BrandMark extends StatelessWidget {
  final double size;

  const BrandMark({super.key, this.size = 34});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          colors: [AppColors.green, Color(0xFF0E8B49)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Icon(
        Icons.graphic_eq,
        size: size * 0.55,
        color: Colors.black,
      ),
    );
  }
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
          ? _placeholder(size)
          : Image.network(
              url!,
              width: size,
              height: size,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => _placeholder(size),
            ),
    );
  }

  Widget _placeholder(double size) => Container(
        width: size,
        height: size,
        color: AppColors.surfaceLight,
        child: Icon(Icons.music_note, size: size * 0.45,
            color: AppColors.muted),
      );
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
