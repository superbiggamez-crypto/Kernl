// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/track.dart';
import '../app_theme.dart';
import 'artwork.dart';

class TrackTile extends StatefulWidget {
  final Track track;
  final bool isCurrent;
  final bool isQueued;
  final bool showDuration;
  final VoidCallback? onTap;
  final VoidCallback? onPlayNow;
  final VoidCallback? onPlayNext;
  final VoidCallback? onAddToQueue;
  final VoidCallback? onOpenArtist;
  final VoidCallback? onWatch;

  const TrackTile({
    super.key,
    required this.track,
    this.isCurrent = false,
    this.isQueued = false,
    this.showDuration = true,
    this.onTap,
    this.onPlayNow,
    this.onPlayNext,
    this.onAddToQueue,
    this.onOpenArtist,
    this.onWatch,
  });

  @override
  State<TrackTile> createState() => _TrackTileState();
}

class _TrackTileState extends State<TrackTile> {
  bool _pressed = false;

  void _handleTap() {
    HapticFeedback.lightImpact();
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final subtitle = widget.track.displayArtist;
    final hasActions = widget.onPlayNow != null ||
        widget.onPlayNext != null ||
        widget.onAddToQueue != null ||
        widget.onOpenArtist != null ||
        widget.onWatch != null;
    return AnimatedScale(
      scale: _pressed ? 0.97 : 1.0,
      duration: AppMotion.fast,
      curve: AppMotion.ease,
      child: AnimatedContainer(
        duration: AppMotion.fast,
        decoration: BoxDecoration(
          color: _pressed
              ? AppColors.surfaceHover
              : widget.isCurrent
                  ? const Color(0x1A1DB954)
                  : Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.card),
        ),
        child: Listener(
          onPointerDown: (_) => setState(() => _pressed = true),
          onPointerUp: (_) => setState(() => _pressed = false),
          onPointerCancel: (_) => setState(() => _pressed = false),
          child: ListTile(
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            leading: CachedArtwork(
              url: widget.track.artworkUrl,
              size: 48,
              radius: AppRadius.small,
            ),
            title: Text(
              widget.track.displayTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppFont.rowTitle.copyWith(
                color: widget.isCurrent ? AppColors.green : AppColors.text,
              ),
            ),
            subtitle: Row(
              children: [
                Text('${_sourceLabel(widget.track.source)} • ',
                    style: AppFont.caption),
                Expanded(
                  child: GestureDetector(
                    onTap: widget.onOpenArtist == null
                        ? null
                        : () {
                            HapticFeedback.selectionClick();
                            widget.onOpenArtist!.call();
                          },
                    child: Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppFont.caption.copyWith(
                        color: widget.onOpenArtist == null
                            ? AppColors.secondaryText
                            : AppColors.green,
                      ),
                    ),
                  ),
                ),
                if (widget.isQueued)
                  const Padding(
                    padding: EdgeInsets.only(left: 6),
                    child: Text(
                      'QUEUED',
                      style: TextStyle(
                        fontFamily: AppFont.family,
                        color: AppColors.green,
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                if (widget.showDuration) ...[
                  const SizedBox(width: 8),
                  Text(widget.track.formattedDuration, style: AppFont.caption),
                ],
              ],
            ),
            trailing: hasActions
                ? PopupMenuButton<String>(
                    color: AppColors.highlight,
                    icon: const Icon(
                      Icons.more_vert,
                      color: AppColors.secondaryText,
                    ),
                    onSelected: (value) {
                      HapticFeedback.lightImpact();
                      switch (value) {
                        case 'next':
                          widget.onPlayNext?.call();
                        case 'queue':
                          widget.onAddToQueue?.call();
                        case 'play':
                          widget.onPlayNow?.call();
                        case 'artist':
                          widget.onOpenArtist?.call();
                        case 'watch':
                          widget.onWatch?.call();
                      }
                    },
                    itemBuilder: (context) => [
                      if (widget.onPlayNext != null)
                        const PopupMenuItem(
                          value: 'next',
                          child: Text('Play next'),
                        ),
                      if (widget.onAddToQueue != null)
                        const PopupMenuItem(
                          value: 'queue',
                          child: Text('Add to queue'),
                        ),
                      if (widget.onPlayNow != null)
                        const PopupMenuItem(
                          value: 'play',
                          child: Text('Play now'),
                        ),
                      if (widget.onOpenArtist != null)
                        const PopupMenuItem(
                          value: 'artist',
                          child: Text('Go to artist'),
                        ),
                      if (widget.track.source == 'youtube' &&
                          widget.onWatch != null)
                        const PopupMenuItem(
                          value: 'watch',
                          child: Text('Watch video'),
                        ),
                    ],
                  )
                : null,
            onTap: widget.onTap == null ? null : _handleTap,
            splashColor: Colors.transparent,
          ),
        ),
      ),
    );
  }
}

String _sourceLabel(String source) => switch (source) {
      'youtube' => 'YouTube',
      'soundcloud' => 'SoundCloud',
      'test' => 'Test',
      _ => source.isEmpty ? 'Song' : source.toUpperCase(),
    };
