import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Native UISheetPresentationController detent selection.
enum KernlDetent { medium, large }

/// Thin wrapper over the Swift detent-sheet helper.
abstract final class KernlDetentSheet {
  static const MethodChannel _channel = MethodChannel(
    'com.kernl.detent_sheet',
  );

  /// Presents a native action sheet with medium/large detents.
  ///
  /// Returns the tapped action index, or null when cancelled/unavailable.
  static Future<int?> present({
    required String title,
    String? message,
    required List<String> actions,
    required KernlDetent detent,
  }) async {
    try {
      return await _channel.invokeMethod<int>('present', <String, dynamic>{
        'title': title,
        'message': message,
        'actions': actions,
        'detent': detent == KernlDetent.large ? 'large' : 'medium',
      });
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}

/// Shows a sheet with native detents on iOS 15+ and a Material bottom sheet
/// everywhere else. Returns the selected action label or null.
Future<String?> showKernlDetentSheet({
  required BuildContext context,
  required String title,
  required List<String> actions,
  String? message,
  Widget? content,
  KernlDetent detent = KernlDetent.medium,
  bool preferNative = true,
}) async {
  if (preferNative &&
      defaultTargetPlatform == TargetPlatform.iOS &&
      actions.isNotEmpty) {
    final index = await KernlDetentSheet.present(
      title: title,
      message: message,
      actions: actions,
      detent: detent,
    );
    if (index != null && index >= 0 && index < actions.length) {
      return actions[index];
    }
    if (!context.mounted) return null;
  }

  if (!context.mounted) return null;
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => _KernlMaterialDetentSheet(
      title: title,
      message: message,
      actions: actions,
      content: content,
      detent: detent,
    ),
  );
}

/// Material-only variant for callers that need an arbitrary widget sheet.
/// Still caps its height to approximate the selected native detent.
Future<T?> showKernlDetentSheetWithBuilder<T>({
  required BuildContext context,
  required Widget Function(BuildContext) builder,
  KernlDetent detent = KernlDetent.medium,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => _KernlDetentContainer(
      detent: detent,
      child: builder(sheetContext),
    ),
  );
}

class _KernlDetentContainer extends StatelessWidget {
  final KernlDetent detent;
  final Widget child;

  const _KernlDetentContainer({required this.detent, required this.child});

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    final maxHeight = detent == KernlDetent.large ? height * 0.9 : height * 0.5;
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SafeArea(child: child),
    );
  }
}

class _KernlMaterialDetentSheet extends StatelessWidget {
  final String title;
  final String? message;
  final List<String> actions;
  final Widget? content;
  final KernlDetent detent;

  const _KernlMaterialDetentSheet({
    required this.title,
    required this.message,
    required this.actions,
    required this.content,
    required this.detent,
  });

  @override
  Widget build(BuildContext context) {
    return _KernlDetentContainer(
      detent: detent,
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 14),
                decoration: BoxDecoration(
                  color: Theme.of(context).dividerColor,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              if (message != null) ...[
                const SizedBox(height: 8),
                Text(message!, style: Theme.of(context).textTheme.bodyMedium),
              ],
              if (content != null) ...[
                const SizedBox(height: 12),
                content!,
              ],
              const SizedBox(height: 16),
              ...actions.map(
                (action) => ListTile(
                  title: Text(action),
                  onTap: () => Navigator.of(context).pop(action),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
