import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// MouseRegion-based hover wrapper with accessible semantics.
///
/// Pointer hover is a desktop/iPad-trackpad affordance only; touch devices see
/// the unchanged child. Labels and hints keep the card readable to VoiceOver.
class KernlHoverCard extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final String? semanticsLabel;
  final String? semanticsHint;
  final bool enabled;
  final Color? color;
  final Color? hoverColor;
  final BoxBorder? border;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry padding;
  final Duration duration;
  final PointerEnterEventListener? onHoverEnter;
  final PointerExitEventListener? onHoverExit;

  const KernlHoverCard({
    super.key,
    required this.child,
    this.onTap,
    this.semanticsLabel,
    this.semanticsHint,
    this.enabled = true,
    this.color,
    this.hoverColor,
    this.border,
    this.borderRadius = const BorderRadius.all(Radius.circular(12)),
    this.padding = EdgeInsets.zero,
    this.duration = const Duration(milliseconds: 120),
    this.onHoverEnter,
    this.onHoverExit,
  });

  @override
  State<KernlHoverCard> createState() => _KernlHoverCardState();
}

class _KernlHoverCardState extends State<KernlHoverCard> {
  bool _hovering = false;

  void _onEnter(PointerEnterEvent event) {
    if (widget.enabled) setState(() => _hovering = true);
    widget.onHoverEnter?.call(event);
  }

  void _onExit(PointerExitEvent event) {
    if (_hovering) setState(() => _hovering = false);
    widget.onHoverExit?.call(event);
  }

  @override
  Widget build(BuildContext context) {
    final interactive = widget.enabled && widget.onTap != null;
    final background = _hovering
        ? widget.hoverColor ?? Theme.of(context).hoverColor
        : widget.color;

    return Semantics(
      container: true,
      button: interactive,
      enabled: interactive,
      label: widget.semanticsLabel,
      hint: widget.semanticsHint,
      child: MouseRegion(
        onEnter: widget.enabled ? _onEnter : null,
        onExit: widget.enabled ? _onExit : null,
        cursor: interactive ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: AnimatedContainer(
          duration: widget.duration,
          decoration: BoxDecoration(
            color: background,
            border: widget.border,
            borderRadius: widget.borderRadius,
          ),
          padding: widget.padding,
          child: GestureDetector(
            onTap: interactive ? widget.onTap : null,
            behavior: interactive ? HitTestBehavior.opaque : HitTestBehavior.deferToChild,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
