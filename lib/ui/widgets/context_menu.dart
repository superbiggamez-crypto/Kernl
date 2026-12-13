import 'package:flutter/material.dart';
import '../app_theme.dart';

/// Context menu widget for long-press actions on songs, playlists, and artwork.
/// Shows a popup menu with actions like Play next, Add to queue, Like, Download.
class ContextMenuButton extends StatelessWidget {
  final Widget child;
  final List<ContextMenuItem> items;
  final VoidCallback? onDismiss;

  const ContextMenuButton({
    super.key,
    required this.child,
    required this.items,
    this.onDismiss = null,
  });

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      icon: const Icon(Icons.more_vert, color: AppColors.secondaryText),
      onSelected: (value) {
        final item = items.firstWhere((item) => item.value == value);
        item.onTap();
      },
      itemBuilder: (context) {
        return items.map((item) {
          return PopupMenuItem(
            value: item.value,
            child: Row(
              children: [
                if (item.icon != null) ...[
                  Icon(item.icon, color: AppColors.secondaryText, size: 20),
                  const SizedBox(width: 12),
                ],
                Text(
                  item.label,
                  style: AppFont.rowTitle.copyWith(
                    color: AppColors.text,
                    fontSize: 14,
                  ),
                ),
              ],
            ),
          );
        }).toList();
      },
    );
  }
}

/// A context menu item.
class ContextMenuItem {
  final String value;
  final String label;
  final IconData? icon;
  final VoidCallback onTap;

  ContextMenuItem({
    required this.value,
    required this.label,
    this.icon,
    required this.onTap,
  });
}

/// Context menu with item previews (iOS 13+ style).
/// Shows a preview of the item along with action buttons.
class ContextMenuPreview extends StatelessWidget {
  final Widget preview;
  final List<ContextMenuItem> items;
  final VoidCallback? onDismiss;

  const ContextMenuPreview({
    super.key,
    required this.preview,
    required this.items,
    this.onDismiss,
  });
  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Preview area
        Container(
          width: double.infinity,
          height: 200,
          decoration: BoxDecoration(
            color: AppColors.highlight,
            borderRadius: BorderRadius.circular(12),
          ),
          child: preview,
        ),
        const SizedBox(height: 12),
        // Menu items
        ...items.map((item) => ListTile(
          leading: item.icon != null
              ? Icon(item.icon, color: AppColors.secondaryText, size: 20)
              : null,
          title: Text(
            item.label,
            style: AppFont.rowTitle.copyWith(
              color: AppColors.text,
              fontSize: 14,
            ),
          ),
          onTap: () {
            onDismiss?.call();
            item.onTap();
          },
        )),
      ],
    );
  }
}
