import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../services/audio_player_service.dart';
import '../../services/battery_monitor.dart';
import '../../services/dj/dj_config.dart';
import '../../services/dj/dj_controller.dart';
import '../app_theme.dart';
import 'artwork.dart';
import 'dj_caption.dart';
import 'dj_panel.dart';

/// Circular DJ toggle on Home. Tap toggles; long-press opens the DJ panel.
class DjOrb extends StatefulWidget {
  const DjOrb({super.key});

  @override
  State<DjOrb> createState() => _DjOrbState();
}

class _DjOrbState extends State<DjOrb> with TickerProviderStateMixin {
  StreamSubscription<bool>? _lowPowerSub;
  late final AnimationController _breath = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  )..repeat(reverse: true);

  @override
  void initState() {
    super.initState();
    _lowPowerSub = BatteryMonitor.instance.isLowPowerModeStream.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _lowPowerSub?.cancel();
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<DjController>(
      builder: (context, dj, _) {
        final player = context.read<AudioPlayerService>();
        final track = player.currentTrack;
        final config = context.watch<DjConfig>();
        final lowPower = config.respectLowPower &&
            BatteryMonitor.instance.isLowPowerMode;
        final reduceMotion = MediaQuery.of(context).disableAnimations || lowPower;
        final active = dj.isOn;
        return FutureBuilder<Color>(
          future: ArtworkPalette.instance.colorFor(track?.artworkUrl),
          initialData: AppColors.green,
          builder: (context, snapshot) {
            final tint = active
                ? ArtworkPalette.instance
                    .tint(snapshot.data ?? AppColors.green, 0.55)
                : AppColors.highlight;
            final scale = active && !reduceMotion
                ? 1.0 + _breath.value * 0.045
                : 1.0;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    GestureDetector(
                      onTap: () => unawaited(_toggle(context, dj)),
                      onLongPress: () => DjPanel.show(context),
                      child: Semantics(
                        button: true,
                        label: active ? 'Turn DJ off' : 'Turn DJ on',
                        child: AnimatedBuilder(
                          animation: _breath,
                          builder: (context, child) => Transform.scale(
                            scale: scale,
                            child: Container(
                              width: 72,
                              height: 72,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: tint,
                                border: Border.all(
                                  color: active ? Colors.white54 : Colors.white24,
                                ),
                                boxShadow: active
                                    ? [
                                        BoxShadow(
                                          color: tint.withOpacity(0.45),
                                          blurRadius: 24,
                                        )
                                      ]
                                    : null,
                              ),
                              alignment: Alignment.center,
                              child: active && dj.state == DjState.thinking
                                  ? const SizedBox(
                                      width: 26,
                                      height: 26,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        valueColor: AlwaysStoppedAnimation<Color>(
                                          AppColors.text,
                                        ),
                                      ),
                                    )
                                  : Text(
                                      'DJ',
                                      style: AppFont.heading.copyWith(
                                        fontSize: 18,
                                        letterSpacing: 1,
                                      ),
                                    ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            active ? 'Kernl DJ' : 'DJ off',
                            style: AppFont.rowTitle,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            active ? dj.status : 'Tap to start a personal set',
                            style: AppFont.caption,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (active) const DjCaption(),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _toggle(BuildContext context, DjController dj) async {
    HapticFeedback.selectionClick();
    final wasOff = !dj.isOn;
    await dj.toggle();
    if (!context.mounted) return;
    if (wasOff && dj.isOn && !dj.introShown) {
      dj.markIntroShown();
      await _showIntro(context);
    }
  }

  Future<void> _showIntro(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Meet your Kernl DJ', style: AppFont.heading),
              const SizedBox(height: 16),
              _introCard(Icons.auto_awesome, 'Picks your next songs',
                  djSystemPromptSparkle),
              _introCard(Icons.record_voice_over, 'Talks between songs',
                  'Short radio lines. Mute the voice any time; captions stay on.'),
              _introCard(Icons.keyboard, 'Type requests anytime',
                  'Ask for a song, a vibe, or “no more of this artist”.'),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  child: const Text('Let’s go'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _introCard(IconData icon, String title, String body) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(
          children: [
            Icon(icon, color: AppColors.green),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: AppFont.rowTitle),
                  const SizedBox(height: 2),
                  Text(body, style: AppFont.caption),
                ],
              ),
            ),
          ],
        ),
      );
}

/// Short, safe intro copy kept separate from the model prompt.
const djSystemPromptSparkle =
    'It learns from what you finish and skip, then builds a flowing set.';
