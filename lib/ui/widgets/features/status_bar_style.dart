import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Which content colour the status bar should use on the current screen.
enum KernlStatusBarMode {
  /// White glyphs for dark KERNL surfaces (player, library, etc.).
  lightContent,

  /// Dark glyphs for light surfaces or sheets.
  darkContent,
}

/// Applies a status bar style to one screen via [AnnotatedRegion].
///
/// Safe on iOS 15+ and on other platforms (values unsupported there are
/// ignored by the engine).
class KernlStatusBarStyle extends StatelessWidget {
  final KernlStatusBarMode mode;
  final Widget child;

  const KernlStatusBarStyle({
    super.key,
    required this.mode,
    required this.child,
  });

  const KernlStatusBarStyle.light({super.key, required this.child})
      : mode = KernlStatusBarMode.lightContent;

  const KernlStatusBarStyle.dark({super.key, required this.child})
      : mode = KernlStatusBarMode.darkContent;

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: KernlStatusBar.styleFor(mode),
      child: child,
    );
  }
}

/// Imperative helpers for screens that cannot wrap their content.
abstract final class KernlStatusBar {
  static SystemUiOverlayStyle styleFor(KernlStatusBarMode mode) {
    final isLight = mode == KernlStatusBarMode.lightContent;
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      statusBarIconBrightness:
          isLight ? Brightness.light : Brightness.dark,
      // iOS reverses the meaning: Brightness.dark means a dark background
      // and therefore light status bar content.
      statusBarBrightness: isLight ? Brightness.dark : Brightness.light,
      systemNavigationBarIconBrightness:
          isLight ? Brightness.light : Brightness.dark,
    );
  }

  static void apply(KernlStatusBarMode mode) =>
      SystemChrome.setSystemUIOverlayStyle(styleFor(mode));

  static void light() => apply(KernlStatusBarMode.lightContent);

  static void dark() => apply(KernlStatusBarMode.darkContent);
}
