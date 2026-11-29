// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../services/dj/dj_config.dart';
import '../../services/dj/dj_controller.dart';
import '../../services/dj/dj_secret_service.dart';
import '../app_theme.dart';

/// All AI DJ settings, keyed off the same controller used by the orb/player.
class DjSettingsSection extends StatefulWidget {
  const DjSettingsSection({super.key});

  @override
  State<DjSettingsSection> createState() => _DjSettingsSectionState();
}

class _DjSettingsSectionState extends State<DjSettingsSection> {
  final _keyController = TextEditingController();
  final _modelController = TextEditingController();

  @override
  void dispose() {
    _keyController.dispose();
    _modelController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Consumer2<DjController, DjConfig>(
      builder: (context, dj, config, _) {
        _modelController.text = config.modelId;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _section('AI DJ'),
            SwitchListTile(
              secondary: const Icon(Icons.auto_awesome, color: AppColors.green),
              title: const Text('AI DJ', style: AppFont.rowTitle),
              subtitle: Text(dj.status, style: AppFont.caption),
              value: config.enabled,
              onChanged: (_) => unawaited(dj.toggle()),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.record_voice_over),
              title: const Text('DJ voice', style: AppFont.rowTitle),
              subtitle: const Text(
                'On-device speech. Captions stay on when muted.',
                style: AppFont.caption,
              ),
              value: config.voiceEnabled,
              onChanged: (value) => unawaited(
                config.update(() => config.voiceEnabled = value),
              ),
            ),
            _section('Voice', compact: true),
            _voicePicker(dj, config),
            _slider(
              label: 'Speech rate',
              value: config.speechRate,
              min: 0.35,
              max: 0.80,
              onChanged: (v) =>
                  unawaited(config.update(() => config.speechRate = v)),
            ),
            _slider(
              label: 'Pitch',
              value: config.speechPitch,
              min: 0.9,
              max: 1.1,
              onChanged: (v) =>
                  unawaited(config.update(() => config.speechPitch = v)),
            ),
            _dropdown<DjTalkFrequency>(
              label: 'Talk frequency',
              value: config.talkFrequency,
              items: const [
                DropdownMenuItem(
                  value: DjTalkFrequency.rarely,
                  child: Text('Rarely'),
                ),
                DropdownMenuItem(
                  value: DjTalkFrequency.sometimes,
                  child: Text('Sometimes'),
                ),
                DropdownMenuItem(
                  value: DjTalkFrequency.often,
                  child: Text('Often'),
                ),
                DropdownMenuItem(
                  value: DjTalkFrequency.onlyWhenChatting,
                  child: Text('Only when chatting'),
                ),
              ],
              onChanged: (v) {
                if (v == null) return;
                unawaited(config.update(() => config.talkFrequency = v));
              },
            ),
            _section('Transitions', compact: true),
            _slider(
              label: 'Crossfade length',
              value: config.crossfadeSeconds,
              min: 0,
              max: 12,
              suffixes: [' sec'],
              onChanged: (v) =>
                  unawaited(config.update(() => config.crossfadeSeconds = v)),
            ),
            _dropdown<DjTransitionStyle>(
              label: 'Transition style',
              value: config.transitionStyle,
              items: const [
                DropdownMenuItem(
                  value: DjTransitionStyle.auto,
                  child: Text('Auto'),
                ),
                DropdownMenuItem(
                  value: DjTransitionStyle.alwaysCrossfade,
                  child: Text('Always crossfade'),
                ),
                DropdownMenuItem(
                  value: DjTransitionStyle.smoothOnly,
                  child: Text('Smooth only'),
                ),
              ],
              onChanged: (v) {
                if (v == null) return;
                unawaited(config.update(() => config.transitionStyle = v));
              },
            ),
            _dropdown<DjDiscoveryLevel>(
              label: 'Discovery level',
              value: config.discoveryLevel,
              items: const [
                DropdownMenuItem(
                  value: DjDiscoveryLevel.familiar,
                  child: Text('Familiar'),
                ),
                DropdownMenuItem(
                  value: DjDiscoveryLevel.balanced,
                  child: Text('Balanced'),
                ),
                DropdownMenuItem(
                  value: DjDiscoveryLevel.adventurous,
                  child: Text('Adventurous'),
                ),
              ],
              onChanged: (v) {
                if (v == null) return;
                unawaited(config.update(() => config.discoveryLevel = v));
              },
            ),
            SwitchListTile(
              secondary: const Icon(Icons.lock_outline),
              title: const Text('DJ credit on lock screen',
                  style: AppFont.rowTitle),
              value: config.lockScreenCredit,
              onChanged: (v) => unawaited(
                config.update(() => config.lockScreenCredit = v),
              ),
            ),
            _section('Key', compact: true),
            ListTile(
              title: Text(dj.keyStatus, style: AppFont.rowTitle),
              subtitle: Text(
                'Usage today: ${dj.callsToday} calls · avg ${dj.averageResponseMs.round()} ms',
                style: AppFont.caption,
              ),
              trailing: TextButton(
                onPressed: () async {
                  final result = await dj.testConnection();
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(result)),
                  );
                },
                child: const Text('Test'),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: TextField(
                controller: _keyController,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                inputFormatters: [FilteringTextInputFormatter.deny(RegExp(r'\\s'))],
                decoration: const InputDecoration(
                  hintText: 'Custom key (optional)',
                ),
                onSubmitted: (value) => unawaited(dj.setCustomKey(value)),
              ),
            ),
            Row(
              children: [
                TextButton(
                  onPressed: () => unawaited(dj.setCustomKey(_keyController.text)),
                  child: const Text('Save custom key'),
                ),
                TextButton(
                  onPressed: () {
                    _keyController.clear();
                    unawaited(dj.clearCustomKey());
                  },
                  child: const Text('Remove'),
                ),
              ],
            ),
            SwitchListTile(
              secondary: const Icon(Icons.battery_saver_outlined),
              title: const Text('Reduce work in Low Power',
                  style: AppFont.rowTitle),
              subtitle: const Text(
                'Keeps captions, skips spoken lines and orb motion.',
                style: AppFont.caption,
              ),
              value: config.respectLowPower,
              onChanged: (v) => unawaited(
                config.update(() => config.respectLowPower = v),
              ),
            ),
            _section('DJ notes', compact: true),
            if (dj.notes.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: Text('No notes yet.', style: AppFont.caption),
              ),
            ...dj.notes.map(
              (note) => ListTile(
                leading: const Icon(Icons.push_pin_outlined, size: 18),
                title: Text(note, style: AppFont.caption),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline),
                  tooltip: 'Forget this note',
                  onPressed: () => unawaited(dj.deleteNote(note)),
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.delete_forever_outlined),
              title: const Text('Clear chat & memory', style: AppFont.rowTitle),
              onTap: () => unawaited(dj.clearChatAndMemory()),
            ),
            ExpansionTile(
              title: const Text('Advanced', style: AppFont.rowTitle),
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: TextField(
                    controller: _modelController,
                    onSubmitted: (value) =>
                        unawaited(config.update(() => config.modelId = value)),
                    decoration: const InputDecoration(labelText: 'Model'),
                  ),
                ),
                _slider(
                  label: 'Calls per hour',
                  value: config.callsPerHour.toDouble(),
                  min: 10,
                  max: 120,
                  onChanged: (v) => unawaited(
                    config.update(() => config.callsPerHour = v.round()),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    DjSecretService.redact(dj.diagnostics.join('\\n')),
                    style: AppFont.caption.copyWith(fontSize: 10),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _voicePicker(DjController dj, DjConfig config) => FutureBuilder<List<String>>(
        future: dj.voices(),
        initialData: const [],
        builder: (context, snapshot) {
          final voices = snapshot.data ?? const <String>[];
          final items = <DropdownMenuItem<String>>[
            const DropdownMenuItem(value: '', child: Text('System default')),
            ...voices.map(
              (v) => DropdownMenuItem(value: v, child: Text(v)),
            ),
          ];
          return _dropdown<String>(
            label: 'Voice',
            value: voices.contains(config.voiceName) ? config.voiceName : '',
            items: items,
            onChanged: (v) => unawaited(
              config.update(() => config.voiceName = v ?? ''),
            ),
          );
        },
      );

  Widget _section(String title, {bool compact = false}) => Padding(
        padding: EdgeInsets.fromLTRB(16, compact ? 12 : 18, 16, 6),
        child: Text(title.toUpperCase(), style: AppFont.caption),
      );

  Widget _slider({
    required String label,
    required double value,
    required double min,
    required double max,
    List<String> suffixes = const [],
    required ValueChanged<double> onChanged,
  }) =>
      ListTile(
        title: Text(label, style: AppFont.rowTitle),
        subtitle: Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          onChanged: onChanged,
        ),
        trailing: Text(
          '${value.toStringAsFixed(1)}${suffixes.isEmpty ? '' : suffixes.first}',
          style: AppFont.caption,
        ),
      );

  Widget _dropdown<T>({
    required String label,
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) =>
      ListTile(
        title: Text(label, style: AppFont.rowTitle),
        trailing: DropdownButton<T>(
          value: value,
          items: items,
          underline: const SizedBox.shrink(),
          onChanged: onChanged,
        ),
      );
}
