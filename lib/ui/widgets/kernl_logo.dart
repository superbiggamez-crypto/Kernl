import 'package:flutter/material.dart';

import '../app_theme.dart';

/// Kernl logo widget. Uses the bundled `assets/branding/kernl_logo.png` asset.
///
/// [size] controls the logo's width/height. When [rounded] is true (the
/// default), the logo is clipped with a small corner radius so it looks good
/// as a lock-screen artwork replacement.
class KernlLogo extends StatelessWidget {
  final double size;
  final bool rounded;

  const KernlLogo({super.key, this.size = 48, this.rounded = false});

  @override
  Widget build(BuildContext context) {
    final image = Image.asset(
      'assets/branding/kernl_logo.png',
      width: size,
      height: size,
      fit: BoxFit.contain,
    );

    if (rounded) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.22),
        child: image,
      );
    }

    return image;
  }
}

/// Tinted variant of the logo: blends the logo into a single colour while
/// preserving its shape. Useful for tinting the logo on dark backgrounds.
class KernlLogoTint extends StatelessWidget {
  final double size;
  final Color color;
  final bool rounded;

  const KernlLogoTint({
    super.key,
    this.size = 48,
    this.color = AppColors.green,
    this.rounded = false,
  });

  @override
  Widget build(BuildContext context) {
    return ColorFiltered(
      colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
      child: KernlLogo(size: size, rounded: rounded),
    );
  }
}
