import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

/// Adds VoiceOver custom actions to any child widget.
///
/// Flutter maps [CustomSemanticsAction]s to iOS accessibility custom actions,
/// so users can swipe to hear "Play", "Next track" and "Open queue" without
/// relying on visual hit targets.
class KernlVoiceOverActions extends StatelessWidget {
  final Widget child;
  final bool isPlaying;
  final VoidCallback? onPlayPause;
  final VoidCallback? onNext;
  final VoidCallback? onOpenQueue;
  final String? label;
  final String? hint;
  final bool container;

  const KernlVoiceOverActions({
    super.key,
    required this.child,
    this.isPlaying = false,
    this.onPlayPause,
    this.onNext,
    this.onOpenQueue,
    this.label,
    this.hint,
    this.container = true,
  });

  static CustomSemanticsAction playPause(bool isPlaying) =>
      CustomSemanticsAction(label: isPlaying ? 'Pause' : 'Play');

  static const CustomSemanticsAction next =
      CustomSemanticsAction(label: 'Next track');

  static const CustomSemanticsAction openQueue =
      CustomSemanticsAction(label: 'Open queue');

  @override
  Widget build(BuildContext context) {
    final hasAction = onPlayPause != null || onNext != null || onOpenQueue != null;
    final customActions = <CustomSemanticsAction, VoidCallback>{};

    if (onPlayPause != null) {
      customActions[playPause(isPlaying)] = onPlayPause!;
    }
    if (onNext != null) {
      customActions[next] = onNext!;
    }
    if (onOpenQueue != null) {
      customActions[openQueue] = onOpenQueue!;
    }

    return Semantics(
      container: container,
      button: hasAction,
      enabled: hasAction,
      label: label,
      hint: hint,
      customSemanticsActions: customActions.isEmpty ? null : customActions,
      child: child,
    );
  }
}
