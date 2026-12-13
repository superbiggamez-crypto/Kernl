import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../services/dj/dj_controller.dart';
import '../app_theme.dart';

/// Glass caption pill shown whenever the DJ speaks, even when muted.
class DjCaption extends StatelessWidget {
  const DjCaption({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<DjController>(
      builder: (context, dj, _) {
        if (dj.caption.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.surfaceHover.withOpacity(0.92),
              borderRadius: BorderRadius.circular(AppRadius.pill),
              border: Border.all(color: Colors.white10),
            ),
            child: Text(
              dj.caption,
              textAlign: TextAlign.center,
              style: AppFont.caption.copyWith(
                color: AppColors.text,
                fontSize: 12,
              ),
            ),
          ),
        );
      },
    );
  }
}
