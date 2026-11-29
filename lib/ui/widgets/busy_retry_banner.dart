import 'package:flutter/material.dart';

import '../../services/extractor_service.dart';
import '../app_theme.dart';

/// Shows the observable proxy-server retry flow:
/// "All servers are busy. Retrying…" followed by the 5s / 15s attempts.
///
/// This widget only listens; it never starts a request or delays playback.
class BusyRetryBanner extends StatelessWidget {
  final ExtractorService extractor;

  const BusyRetryBanner({super.key, required this.extractor});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<BusyRetryStatus>(
      stream: extractor.busyRetryStatus,
      initialData: extractor.lastBusyRetryStatus,
      builder: (context, snapshot) {
        final status = snapshot.data;
        if (status == null || status.done) return const SizedBox.shrink();

        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.highlight,
              borderRadius: BorderRadius.circular(AppRadius.card),
            ),
            child: Row(
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor:
                        AlwaysStoppedAnimation<Color>(AppColors.green),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        BusyRetryStatus.busyMessage,
                        style: AppFont.rowTitle,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        status.attempt == 0
                            ? 'Trying again in ${status.nextRetryIn.inSeconds}s.'
                            : 'Retry ${status.attempt} of 2.',
                        style: AppFont.caption,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
