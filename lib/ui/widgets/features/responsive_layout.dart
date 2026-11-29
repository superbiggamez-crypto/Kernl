import 'package:flutter/material.dart';

/// Width at which KERNL switches from bottom navigation to a two-column rail.
abstract final class KernlLayoutBreakpoints {
  static const double compactMax = 767;
  static const double wideMin = 768;
  static const double expandedRailMin = 1100;
}

/// Shell that keeps the existing bottom navigation on compact screens and
/// uses a NavigationRail + content column on iPad / wide windows.
///
/// The caller owns the tab bodies and passes the existing bottom bar (including
/// the mini player) as [compactBottom]. On wide layouts supply a smaller
/// [wideBottom] if the mini player should remain visible.
class KernlResponsiveShell extends StatelessWidget {
  final int selectedIndex;
  final ValueChanged<int>? onDestinationSelected;
  final List<NavigationDestination> destinations;
  final Widget child;
  final Widget? compactBottom;
  final Widget? wideBottom;
  final Widget? railLeading;
  final Widget? railTrailing;
  final double breakpoint;
  final bool extendedRail;
  final Color? backgroundColor;
  final Color? railBackgroundColor;
  final Color? dividerColor;

  const KernlResponsiveShell({
    super.key,
    required this.selectedIndex,
    required this.destinations,
    required this.child,
    this.onDestinationSelected,
    this.compactBottom,
    this.wideBottom,
    this.railLeading,
    this.railTrailing,
    this.breakpoint = KernlLayoutBreakpoints.wideMin,
    this.extendedRail = true,
    this.backgroundColor,
    this.railBackgroundColor,
    this.dividerColor,
  });

  /// True when the available width should use the two-column layout.
  static bool isWide(BuildContext context, [double breakpoint = KernlLayoutBreakpoints.wideMin]) =>
      MediaQuery.sizeOf(context).width >= breakpoint;

  bool _isWide(BuildContext context) => isWide(context, breakpoint);

  @override
  Widget build(BuildContext context) {
    final wide = _isWide(context);
    final theme = Theme.of(context);
    final background = backgroundColor ?? theme.scaffoldBackgroundColor;

    if (wide && destinations.isNotEmpty) {
      final index = selectedIndex.clamp(0, destinations.length - 1);
      return Scaffold(
        backgroundColor: background,
        body: SafeArea(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              NavigationRail(
                selectedIndex: index,
                onDestinationSelected: onDestinationSelected,
                extended: extendedRail,
                backgroundColor: railBackgroundColor ?? Colors.transparent,
                leading: railLeading,
                trailing: railTrailing,
                labelType: extendedRail
                    ? NavigationRailLabelType.none
                    : NavigationRailLabelType.all,
                destinations: [
                  for (final destination in destinations)
                    NavigationRailDestination(
                      icon: destination.icon,
                      selectedIcon: destination.selectedIcon ?? destination.icon,
                      label: Text(destination.label),
                    ),
                ],
              ),
              VerticalDivider(
                width: 1,
                thickness: 1,
                color: dividerColor ?? theme.dividerColor.withOpacity(0.3),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: child),
                    if (wideBottom != null) wideBottom!,
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: background,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: child),
            if (compactBottom != null) compactBottom!,
          ],
        ),
      ),
    );
  }
}
