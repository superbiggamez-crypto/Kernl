// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../services/audio_player_service.dart';
import '../services/extractor_service.dart';
import '../services/history_manager.dart';
import '../services/import/import_service.dart';
import '../services/temp_file_manager.dart';
import 'app_theme.dart';
import 'import_screen.dart';
import 'widgets/dj_settings.dart';
import 'widgets/kernl_logo.dart';

class SettingsScreen extends StatefulWidget {
  final ImportService importService;

  const SettingsScreen({
    super.key,
    required this.importService,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _clientIdController = TextEditingController();
  final _clientIdFocus = FocusNode();
  bool _initialised = false;
  bool _autoDetectClientId = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialised) return;
    _initialised = true;
    final extractor = context.read<ExtractorService>();
    _clientIdController.text = extractor.soundCloudClientId;
    _autoDetectClientId = extractor.soundCloudClientId.trim().isEmpty;
  }

  @override
  void dispose() {
    _clientIdController.dispose();
    _clientIdFocus.dispose();
    super.dispose();
  }

  Future<void> _saveClientId() async {
    final extractor = context.read<ExtractorService>();
    final value = _clientIdController.text.trim();
    extractor.soundCloudClientId = _autoDetectClientId ? '' : value;
    extractor.invalidateClientId();
    await extractor.saveSettings();
    _clientIdFocus.unfocus();
    HapticFeedback.selectionClick();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          _autoDetectClientId || value.isNotEmpty
              ? 'SoundCloud settings saved.'
              : 'Paste a client ID or leave auto-detect on.',
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final extractor = context.read<ExtractorService>();

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: ListView(
          key: const PageStorageKey<String>('settings_scroll'),
          padding: const EdgeInsets.only(bottom: 110),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
              child: Row(
                children: [
                  const Expanded(
                    child: Text('Settings', style: AppFont.heading),
                  ),
                  IconButton(
                    icon: const Icon(Icons.keyboard_arrow_down, size: 28),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ],
              ),
            ),
            _section('Playback'),
            _switchRow(
              title: 'Auto-detect SoundCloud client ID',
              subtitle: 'Refreshes the public API key when it expires.',
              value: _autoDetectClientId,
              onChanged: (value) {
                HapticFeedback.selectionClick();
                setState(() => _autoDetectClientId = value);
                unawaited(_saveClientId());
              },
            ),
            if (!_autoDetectClientId)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(AppRadius.card),
                  ),
                  child: TextField(
                    controller: _clientIdController,
                    focusNode: _clientIdFocus,
                    onSubmitted: (_) => unawaited(_saveClientId()),
                    style: const TextStyle(
                      fontFamily: AppFont.family,
                      fontSize: 12,
                      color: AppColors.text,
                    ),
                    decoration: const InputDecoration(
                      border: InputBorder.none,
                      hintText: 'Paste client_id',
                      hintStyle: AppFont.caption,
                    ),
                  ),
                ),
              ),
            ListTile(
              leading:
                  const Icon(Icons.show_chart, color: AppColors.secondaryText),
              title: const Text('Stream quality', style: AppFont.rowTitle),
              subtitle: Text(_qualityLabel(extractor.quality),
                  style: AppFont.caption),
              trailing: DropdownButton<AudioQuality>(
                value: extractor.quality,
                dropdownColor: AppColors.highlight,
                underline: const SizedBox.shrink(),
                style: const TextStyle(
                  fontFamily: AppFont.family,
                  fontSize: 12,
                  color: AppColors.text,
                ),
                items: const [
                  DropdownMenuItem(
                    value: AudioQuality.auto,
                    child: Text('Auto'),
                  ),
                  DropdownMenuItem(
                    value: AudioQuality.high,
                    child: Text('High'),
                  ),
                  DropdownMenuItem(
                    value: AudioQuality.dataSaver,
                    child: Text('Data saver'),
                  ),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  HapticFeedback.selectionClick();
                  setState(() => extractor.setQuality(value));
                  unawaited(extractor.saveSettings());
                },
              ),
            ),
            _section('Import'),
            _plainRow(
              icon: Icons.import_export,
              title: 'Import playlist',
              subtitle: 'Paste a Spotify, YouTube, SoundCloud or Deezer link.',
              onTap: () async {
                await Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => ImportScreen(
                      importService: widget.importService,
                    ),
                  ),
                );
              },
            ),
            if (kDebugMode)
              _plainRow(
                icon: Icons.bug_report_outlined,
                title: 'Play test stream',
                subtitle: 'Debug: known-good HTTPS MP3 through the player.',
                onTap: () {
                  HapticFeedback.lightImpact();
                  unawaited(
                    context.read<AudioPlayerService>().playTestStream(),
                  );
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Playing debug test stream…'),
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                },
              ),
            const DjSettingsSection(),
            _section('Storage'),
            _plainRow(
              icon: Icons.delete_sweep_outlined,
              title: 'Clean temporary files',
              subtitle: 'Removes leftover cache from older versions.',
              onTap: () async {
                HapticFeedback.lightImpact();
                await TempFileManager.instance.clearAllTempFiles();
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Temporary files cleared.'),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              },
            ),
            _plainRow(
              icon: Icons.history,
              title: 'Clear listening history',
              subtitle: 'Also removes recent searches.',
              onTap: () async {
                HapticFeedback.lightImpact();
                await HistoryManager.instance.clearHistory();
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('History cleared.'),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              },
            ),
            _section('About'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  KernlLogo(size: 32, rounded: false),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'KERNL',
                          style: AppFont.heading,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'KERNL 2.0 • iOS',
                          style: AppFont.eyebrow,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Kernl streams audio directly from public sources. '
                          'No ads, no track downloads, and no analytics. Music '
                          'and artwork belong to their respective rights '
                          'holders.',
                          style: AppFont.caption,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _qualityLabel(AudioQuality quality) => switch (quality) {
        AudioQuality.auto => 'Auto (recommended)',
        AudioQuality.high => 'Prefer highest bitrate',
        AudioQuality.dataSaver => 'Prefer smallest bitrate',
      };

  Widget _section(String title) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
        child: Text(title.toUpperCase(), style: AppFont.eyebrow),
      );

  Widget _switchRow({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return ListTile(
      title: Text(title, style: AppFont.rowTitle),
      subtitle: Text(subtitle, style: AppFont.caption),
      trailing: Switch(value: value, onChanged: onChanged),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
    );
  }

  Widget _plainRow({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return ListTile(
      leading: Icon(icon, color: AppColors.secondaryText),
      title: Text(title, style: AppFont.rowTitle),
      subtitle: Text(subtitle, style: AppFont.caption),
      trailing: const Icon(
        Icons.chevron_right,
        color: AppColors.tertiaryText,
        size: 18,
      ),
      onTap: onTap,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
    );
  }
}
