// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';

/// Dark design tokens. Layout and motion are inspired by modern music apps;
/// branding, fonts and assets are original to Kernl.
abstract final class AppColors {
  static const Color background = Color(0xFF121212);
  static const Color surface = Color(0xFF181818);
  static const Color surfaceHover = Color(0xFF2A2A2A);
  static const Color highlight = Color(0xFF282828);
  static const Color green = Color(0xFF1DB954);
  static const Color greenPressed = Color(0xFF1ED760);
  static const Color text = Color(0xFFFFFFFF);
  static const Color secondaryText = Color(0xFFB3B3B3);
  static const Color tertiaryText = Color(0xFF727272);
  static const Color divider = Color(0xFF282828);
  static const Color danger = Color(0xFFE22134);

  // Backwards-compatible aliases used by older widgets.
  static const Color muted = secondaryText;
  static const Color faint = tertiaryText;
  static const Color surfaceLight = highlight;
  static const Color surfaceRaised = highlight;
  static const Color greenDark = green;

  // Accessibility-aware color helpers.
  /// Returns a surface color with reduced transparency effect.
  /// When reduceTransparency is true, returns a solid surface color instead
  /// of a translucent one.
  static Color surfaceForReducedTransparency(bool reduceTransparency) {
    return reduceTransparency ? surface : surface;
  }

  /// Returns secondary text color with increased contrast.
  /// When increaseContrast is true, returns a brighter color.
  static Color secondaryTextForIncreaseContrast(bool increaseContrast) {
    return increaseContrast ? Colors.white : secondaryText;
  }

  /// Returns tertiary text color with increased contrast.
  static Color tertiaryTextForIncreaseContrast(bool increaseContrast) {
    return increaseContrast ? Colors.white : tertiaryText;
  }

  /// Returns divider color with increased contrast.
  static Color dividerForIncreaseContrast(bool increaseContrast) {
    return increaseContrast ? Colors.white : divider;
  }

  /// Returns highlight color with increased contrast.
  static Color highlightForIncreaseContrast(bool increaseContrast) {
    return increaseContrast ? Colors.white : highlight;
  }
}

abstract final class AppRadius {
  static const double small = 4;
  static const double medium = 8;
  static const double card = 8;
  static const double pill = 999;
}

abstract final class AppMotion {
  static const Duration fast = Duration(milliseconds: 200);
  static const Duration normal = Duration(milliseconds: 280);
  static const Curve ease = Cubic(0.215, 0.61, 0.355, 1); // easeOutCubic

  /// Returns motion duration adjusted for reduce motion setting.
  /// When reduceMotion is true, returns a faster duration.
  static Duration motionDuration(Duration duration, bool reduceMotion) {
    return reduceMotion ? Duration.zero : duration;
  }

  /// Returns true if animations should be reduced.
  static bool shouldReduceAnimation(bool reduceMotion) {
    return reduceMotion;
  }
}

abstract final class AppFont {
  static const String family = 'Montserrat';

  static const TextStyle display = TextStyle(
    fontFamily: family,
    fontSize: 30,
    height: 1.1,
    fontWeight: FontWeight.w800,
    letterSpacing: -1.2,
    color: AppColors.text,
  );
  static const TextStyle heading = TextStyle(
    fontFamily: family,
    fontSize: 24,
    height: 1.15,
    fontWeight: FontWeight.w800,
    letterSpacing: -0.8,
    color: AppColors.text,
  );
  static const TextStyle title = TextStyle(
    fontFamily: family,
    fontSize: 16,
    fontWeight: FontWeight.w500,
    color: AppColors.text,
  );
  static const TextStyle rowTitle = TextStyle(
    fontFamily: family,
    fontSize: 14,
    fontWeight: FontWeight.w600,
    color: AppColors.text,
  );
  static const TextStyle subtitle = TextStyle(
    fontFamily: family,
    fontSize: 13,
    fontWeight: FontWeight.w400,
    color: AppColors.secondaryText,
  );
  static const TextStyle caption = TextStyle(
    fontFamily: family,
    fontSize: 11,
    fontWeight: FontWeight.w500,
    color: AppColors.tertiaryText,
  );
  static const TextStyle eyebrow = TextStyle(
    fontFamily: family,
    fontSize: 10,
    fontWeight: FontWeight.w700,
    letterSpacing: 1.4,
    color: AppColors.secondaryText,
  );

  /// Returns a text style with adjusted font size for dynamic type.
  /// When boldText is true, increases font weight.
  static TextStyle withAccessibility(TextStyle style, {
    bool boldText = false,
    double textScaleFactor = 1.0,
  }) {
    return style.copyWith(
      fontWeight: boldText ? FontWeight.w800 : style.fontWeight,
      fontSize: style.fontSize! * textScaleFactor,
    );
  }
}

ThemeData buildAppTheme() {
  const scheme = ColorScheme.dark(
    primary: AppColors.green,
    onPrimary: Colors.black,
    secondary: AppColors.green,
    onSecondary: Colors.black,
    surface: AppColors.surface,
    onSurface: AppColors.text,
    error: AppColors.danger,
    onError: Colors.white,
    outline: AppColors.divider,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    primaryColor: AppColors.green,
    scaffoldBackgroundColor: AppColors.background,
    canvasColor: AppColors.background,
    fontFamily: AppFont.family,
    textTheme: const TextTheme(
      displayLarge: AppFont.display,
      displayMedium: AppFont.heading,
      titleLarge: AppFont.heading,
      titleMedium: AppFont.title,
      bodyLarge: AppFont.subtitle,
      bodyMedium: AppFont.subtitle,
      bodySmall: AppFont.caption,
      labelLarge: AppFont.rowTitle,
      labelMedium: AppFont.caption,
      labelSmall: AppFont.eyebrow,
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: AppFont.heading,
      iconTheme: IconThemeData(color: AppColors.text),
    ),
    iconTheme: const IconThemeData(color: AppColors.text),
    dividerColor: AppColors.divider,
    // Solid, quiet chrome. Translucent nav/input surfaces looked noisy over
    // artwork and made text hard to read.
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.highlight,
      contentPadding:
          const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      hintStyle: AppFont.caption.copyWith(color: AppColors.tertiaryText),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(28),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(28),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(28),
        borderSide: const BorderSide(color: AppColors.green, width: 1),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: AppColors.highlight,
      selectedColor: AppColors.green.withOpacity(0.24),
      side: BorderSide.none,
      labelStyle: AppFont.caption.copyWith(color: AppColors.text),
      secondaryLabelStyle: AppFont.caption.copyWith(color: AppColors.text),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: AppColors.background,
      surfaceTintColor: Colors.transparent,
      indicatorColor: Colors.transparent,
      shadowColor: Colors.transparent,
      elevation: 0,
    ),
    sliderTheme: const SliderThemeData(
      activeTrackColor: AppColors.text,
      inactiveTrackColor: Color(0xFF4D4D4D),
      thumbColor: AppColors.text,
      overlayColor: Color(0x33FFFFFF),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith<Color?>(
        (states) => states.contains(WidgetState.selected)
            ? Colors.black
            : AppColors.secondaryText,
      ),
      trackColor: WidgetStateProperty.resolveWith<Color?>(
        (states) => states.contains(WidgetState.selected)
            ? AppColors.green
            : AppColors.highlight,
      ),
    ),
    splashFactory: InkRipple.splashFactory,
  );
}

/// Card with Spotify-style flat surfaces and a subtle pressed scale.
class PressableCard extends StatefulWidget {
  final Widget child;
  final Color color;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final double radius;

  const PressableCard({
    super.key,
    required this.child,
    this.color = AppColors.surface,
    this.padding = const EdgeInsets.all(12),
    this.onTap,
    this.radius = AppRadius.card,
  });

  @override
  State<PressableCard> createState() => _PressableCardState();
}

class _PressableCardState extends State<PressableCard> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown:
          widget.onTap == null ? null : (_) => setState(() => _pressed = true),
      onTapUp:
          widget.onTap == null ? null : (_) => setState(() => _pressed = false),
      onTapCancel:
          widget.onTap == null ? null : () => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _pressed ? 0.97 : 1.0,
        duration: AppMotion.fast,
        curve: AppMotion.ease,
        child: AnimatedContainer(
          duration: AppMotion.fast,
          padding: widget.padding,
          decoration: BoxDecoration(
            color: _pressed ? AppColors.surfaceHover : widget.color,
            borderRadius: BorderRadius.circular(widget.radius),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

class SectionTitle extends StatelessWidget {
  final String title;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;

  const SectionTitle({
    super.key,
    required this.title,
    this.trailing,
    this.padding = const EdgeInsets.fromLTRB(16, 20, 16, 10),
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: const TextStyle(
                fontFamily: AppFont.family,
                fontSize: 18,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.4,
                color: AppColors.text,
              ),
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  final IconData? icon;
  final String title;
  final String message;
  final Widget? action;
  final Widget? logo;

  const EmptyState({
    super.key,
    this.icon,
    required this.title,
    required this.message,
    this.action,
    this.logo,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (logo != null) ...[
              logo!,
              const SizedBox(height: 18),
            ] else ...[
              Container(
                width: 88,
                height: 88,
                decoration: const BoxDecoration(
                  color: AppColors.highlight,
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 40, color: AppColors.tertiaryText),
              ),
              const SizedBox(height: 18),
            ],
            Text(title, style: AppFont.rowTitle, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(
              message,
              style: AppFont.caption,
              textAlign: TextAlign.center,
            ),
            if (action != null) ...[
              const SizedBox(height: 18),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

class GreenButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool compact;

  const GreenButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: AppColors.green,
        foregroundColor: Colors.black,
        disabledBackgroundColor: AppColors.highlight,
        disabledForegroundColor: AppColors.tertiaryText,
        shape: const StadiumBorder(),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 14 : 20,
          vertical: compact ? 8 : 12,
        ),
        textStyle: const TextStyle(
          fontFamily: AppFont.family,
          fontWeight: FontWeight.w700,
          fontSize: 12,
        ),
      ),
      onPressed: onPressed,
      icon: Icon(icon ?? Icons.play_arrow, size: compact ? 15 : 17),
      label: Text(label),
    );
  }
}
