// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';

import '../app_theme.dart';

/// Lightweight loading skeleton with a 220 ms shimmer.
class ShimmerBox extends StatefulWidget {
  final double width;
  final double height;
  final double radius;

  const ShimmerBox({
    super.key,
    this.width = double.infinity,
    this.height = 12,
    this.radius = AppRadius.small,
  });

  @override
  State<ShimmerBox> createState() => _ShimmerBoxState();
}

class _ShimmerBoxState extends State<ShimmerBox>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final tween = Tween<double>(begin: 0.55, end: 1.0);
        final opacity = tween.evaluate(
          CurvedAnimation(parent: _controller, curve: AppMotion.ease),
        );
        return Container(
          width: widget.width,
          height: widget.height,
          decoration: BoxDecoration(
            color: AppColors.secondaryText.withValues(
              alpha: 0.14 + (opacity - 0.55) * 0.36,
            ),
            borderRadius: BorderRadius.circular(widget.radius),
          ),
        );
      },
    );
  }
}

class TrackRowSkeleton extends StatelessWidget {
  const TrackRowSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          ShimmerBox(width: 48, height: 48, radius: AppRadius.small),
          SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ShimmerBox(width: 180, height: 12),
                SizedBox(height: 8),
                ShimmerBox(width: 120, height: 10),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
