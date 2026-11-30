import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../services/audio_player_service.dart';
import '../../services/dj/dj_controller.dart';
import '../../services/dj/dj_memory.dart';
import '../app_theme.dart';

/// Bottom sheet with DJ status, upcoming picks, chat, and quick requests.
class DjPanel extends StatefulWidget {
  const DjPanel({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.background,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => AnimatedPadding(
        // Modal sheets do not move for the keyboard on their own. Lift the
        // whole sheet, not just the input row, or the field ends up covered
        // and typing feels stuck.
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
        ),
        duration: const Duration(milliseconds: 150),
        curve: Curves.decelerate,
        child: const Padding(
          padding: EdgeInsets.only(bottom: 16),
          child: DjPanel(),
        ),
      ),
    );
  }

  @override
  State<DjPanel> createState() => _DjPanelState();
}

class _DjPanelState extends State<DjPanel> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<DjController>(
      builder: (context, dj, _) {
        final keyboardHeight = MediaQuery.of(context).viewInsets.bottom;
        final sheetHeight =
            (MediaQuery.of(context).size.height - keyboardHeight) * 0.82;
        return SafeArea(
          child: SizedBox(
            height: sheetHeight,
            child: Column(
              children: [
                _header(dj),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                    children: [
                      const Text('Up next from the DJ', style: AppFont.title),
                      const SizedBox(height: 8),
                      if (dj.picks.isEmpty)
                        const Text(
                          'No picks yet. Turn the DJ on or give it a request.',
                          style: AppFont.caption,
                        )
                      else
                        ReorderableListView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: dj.picks.length.clamp(0, 5),
                          onReorder: dj.reorderPick,
                          itemBuilder: (context, index) {
                            final pick = dj.picks[index];
                            return Dismissible(
                              key: ValueKey(
                                  '${pick.track.source}|${pick.track.id}'),
                              direction: DismissDirection.endToStart,
                              onDismissed: (_) => dj.removePickAt(index),
                              background: Container(
                                alignment: Alignment.centerRight,
                                padding: const EdgeInsets.only(right: 16),
                                color: AppColors.danger.withOpacity(0.5),
                                child: const Icon(Icons.delete_outline),
                              ),
                              child: ListTile(
                                leading: const CircleAvatar(
                                  child: Text('DJ'),
                                ),
                                title: Text(pick.track.displayTitle),
                                subtitle: Text(pick.reason),
                                onTap: () => unawaited(dj.playPickNow(index)),
                              ),
                            );
                          },
                        ),
                      const SizedBox(height: 18),
                      const Text('Chat', style: AppFont.title),
                      const SizedBox(height: 8),
                      ...dj.messages.map(_message),
                    ],
                  ),
                ),
                _quickChips(dj),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _controller,
                          enabled: !dj.isProcessingChat,
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => _send(dj),
                          decoration: const InputDecoration(
                            hintText: 'Ask the DJ for anything…',
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.send),
                        onPressed: dj.isProcessingChat ? null : () => _send(dj),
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

  Widget _header(DjController dj) => Row(
        children: [
          const CircleAvatar(
            backgroundColor: AppColors.highlight,
            child: Text('DJ', style: TextStyle(color: AppColors.green)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(dj.status, style: AppFont.title),
                Text(dj.keyStatus, style: AppFont.caption),
              ],
            ),
          ),
          IconButton(
            tooltip: dj.voiceMuted ? 'Unmute DJ' : 'Mute DJ',
            icon: Icon(
              dj.voiceMuted ? Icons.volume_off : Icons.volume_up,
            ),
            onPressed: dj.toggleMute,
          ),
          IconButton(
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      );

  Widget _message(DjMessage message) => Align(
        alignment: message.role == 'user'
            ? Alignment.centerRight
            : Alignment.centerLeft,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: message.role == 'user'
                ? AppColors.green.withOpacity(0.28)
                : AppColors.surfaceHover,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Text(
            message.text,
            style:
                AppFont.caption.copyWith(color: AppColors.text, fontSize: 13),
          ),
        ),
      );

  Widget _quickChips(DjController dj) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            for (final chip in [
              'More like this',
              'Chill',
              'Hype',
              'Throwbacks',
              'Surprise me',
              if (context.read<AudioPlayerService>().currentTrack != null)
                'Skip this artist',
            ])
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ActionChip(
                  label: Text(chip, style: AppFont.caption),
                  onPressed: dj.isProcessingChat
                      ? null
                      : () => unawaited(dj.sendChat(chip)),
                ),
              ),
          ],
        ),
      );

  void _send(DjController dj) {
    final text = _controller.text;
    if (text.trim().isEmpty || dj.isProcessingChat) return;
    _controller.clear();
    FocusScope.of(context).unfocus();
    unawaited(dj.sendChat(text));
  }
}
