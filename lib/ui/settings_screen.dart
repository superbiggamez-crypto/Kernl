import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/discord_presence_service.dart';
import '../services/extractor_service.dart';
import '../services/history_manager.dart';
import '../services/temp_file_manager.dart';
import 'app_theme.dart';

/// Settings screen — real storage + quality controls.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final ExtractorService _extractor;
  late final TempFileManager _tempFiles;
  late final HistoryManager _history;
  late final DiscordPresenceService _discord;

  final _clientIdController = TextEditingController();
  final _webhookController = TextEditingController();
  final _buttonUrlController = TextEditingController(
    text: DiscordPresenceService.defaultButtonUrl,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _extractor = context.read<ExtractorService>();
    _tempFiles = context.read<TempFileManager>();
    _history = context.read<HistoryManager>();
    _discord = context.read<DiscordPresenceService>();
    _clientIdController.text = _extractor.soundCloudClientId;
    _webhookController.text = _discord.webhookUrl;
    _buttonUrlController.text = _discord.buttonUrl;
  }

  @override
  void dispose() {
    _clientIdController.dispose();
    _webhookController.dispose();
    _buttonUrlController.dispose();
    super.dispose();
  }

  void _toast(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? AppColors.danger : AppColors.greenDark,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _clearTempFiles() async {
    await _tempFiles.clearAllTempFiles();
    _toast('Temporary files cleared');
  }

  Future<void> _clearHistory() async {
    await _history.clearHistory();
    _toast('Play history cleared');
  }

  void _saveClientId() {
    _extractor.soundCloudClientId = _clientIdController.text.trim();
    setState(() {});
    _toast(_extractor.soundCloudClientId.isEmpty
        ? 'Auto-detection enabled'
        : 'Client ID saved');
  }

  Future<void> _saveDiscord() async {
    final webhook = _webhookController.text.trim();
    if (webhook.isNotEmpty && !webhook.startsWith('https://')) {
      _toast('Webhook must be an https:// URL', error: true);
      return;
    }

    await _discord.configure(
      webhookUrl: webhook,
      buttonUrl: _buttonUrlController.text.trim(),
    );
    if (!mounted) return;
    setState(() {});
    _toast(webhook.isEmpty ? 'Discord presence off' : 'Discord presence saved');
  }

  Future<void> _testDiscord() async {
    final error = await _discord.test();
    _toast(error == null ? 'Test message sent to Discord' : 'Discord error: $error',
        error: error != null);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 100),
        children: [
          const SizedBox(height: 8),
          _sectionTitle('AUDIO'),
          _card(
            child: ListTile(
              leading: const Icon(Icons.equalizer, color: AppColors.green),
              title: const Text(
                'Audio quality',
                style: TextStyle(color: AppColors.text, fontSize: 14),
              ),
              subtitle: const Text(
                'Auto always picks the best AAC/m4a stream',
                style: TextStyle(color: AppColors.muted, fontSize: 11),
              ),
              trailing: DropdownButton<String>(
                dropdownColor: AppColors.surfaceLight,
                underline: const SizedBox.shrink(),
                value: _qualityLabel,
                items: const [
                  DropdownMenuItem(value: 'auto', child: Text('Auto')),
                  DropdownMenuItem(value: 'high', child: Text('High')),
                  DropdownMenuItem(value: 'saver', child: Text('Data Saver')),
                ],
                onChanged: (value) {
                  setState(() {
                    _extractor.quality = value == 'high'
                        ? AudioQuality.high
                        : value == 'saver'
                            ? AudioQuality.dataSaver
                            : AudioQuality.auto;
                  });
                },
              ),
            ),
          ),

          _sectionTitle('SOUNDCLOUD'),
          _card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.cloud, color: AppColors.green, size: 20),
                      SizedBox(width: 10),
                      Text(
                        'Client ID (optional override)',
                        style: TextStyle(
                          color: AppColors.text,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Kernl auto-detects the current ID. Leave this blank unless detection fails.',
                    style: TextStyle(color: AppColors.muted, fontSize: 11),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _clientIdController,
                    style: const TextStyle(
                        color: AppColors.text, fontSize: 12),
                    decoration: InputDecoration(
                      hintText: 'client_id (leave blank for auto-detect)',
                      hintStyle: const TextStyle(color: AppColors.faint),
                      filled: true,
                      fillColor: AppColors.surfaceLight,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 12),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none,
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: AppColors.green),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerRight,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.green,
                        foregroundColor: Colors.black,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                      onPressed: _saveClientId,
                      child: const Text('SAVE'),
                    ),
                  ),
                ],
              ),
            ),
          ),

          _sectionTitle('DISCORD PRESENCE'),
          _card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.forum_outlined,
                          color: AppColors.green, size: 20),
                      SizedBox(width: 10),
                      Text(
                        'Show what you play in Discord',
                        style: TextStyle(
                          color: AppColors.text,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Discord has no public RPC API for iPhone apps. This bridge '
                    'posts Kernl 2.0 song updates to a channel webhook with '
                    'artwork, progress and a "made by vor" button. Blank = off.',
                    style: TextStyle(color: AppColors.muted, fontSize: 11),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Icon(
                        _discord.isEnabled
                            ? Icons.check_circle
                            : Icons.info_outline,
                        size: 15,
                        color: _discord.isEnabled
                            ? AppColors.green
                            : const Color(0xFFFFB74D),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _discord.isEnabled
                            ? 'Presence ON'
                            : 'Presence OFF — add a webhook below',
                        style: TextStyle(
                          color: _discord.isEnabled
                              ? AppColors.green
                              : const Color(0xFFFFB74D),
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _webhookController,
                    style: const TextStyle(
                        color: AppColors.text, fontSize: 12),
                    decoration: InputDecoration(
                      hintText: 'https://discord.com/api/webhooks/...',
                      hintStyle: const TextStyle(color: AppColors.faint),
                      filled: true,
                      fillColor: AppColors.surfaceLight,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 12),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none,
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: AppColors.green),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _buttonUrlController,
                    style: const TextStyle(
                        color: AppColors.text, fontSize: 12),
                    decoration: InputDecoration(
                      hintText: '"made by vor" button URL',
                      hintStyle: const TextStyle(color: AppColors.faint),
                      filled: true,
                      fillColor: AppColors.surfaceLight,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 12),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none,
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: AppColors.green),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: _testDiscord,
                        child: const Text(
                          'TEST',
                          style: TextStyle(
                            color: AppColors.muted,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.green,
                          foregroundColor: Colors.black,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                        onPressed: _saveDiscord,
                        child: const Text('SAVE PRESENCE'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          _sectionTitle('STORAGE'),
          _card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.delete_sweep,
                      color: Color(0xFFFF8A80)),
                  title: const Text('Clear temporary files',
                      style: TextStyle(color: AppColors.text, fontSize: 14)),
                  subtitle: const Text('Delete cached playback files',
                      style: TextStyle(color: AppColors.muted, fontSize: 11)),
                  onTap: _clearTempFiles,
                ),
                const Divider(height: 1, color: Color(0xFF2A2A2A)),
                ListTile(
                  leading: const Icon(Icons.history,
                      color: Color(0xFFFF8A80)),
                  title: const Text('Clear play history',
                      style: TextStyle(color: AppColors.text, fontSize: 14)),
                  subtitle: const Text('Reset Smart DJ learning data',
                      style: TextStyle(color: AppColors.muted, fontSize: 11)),
                  onTap: _clearHistory,
                ),
              ],
            ),
          ),

          _sectionTitle('ABOUT'),
          _card(
            child: const ListTile(
              leading: Icon(Icons.graphic_eq, color: AppColors.green),
              title: Text('Kernl 2.0',
                  style: TextStyle(color: AppColors.text, fontSize: 14)),
              subtitle: Text(
                'Ad-free YouTube Music + SoundCloud player',
                style: TextStyle(color: AppColors.muted, fontSize: 11),
              ),
              trailing: Text(
                'v1.0',
                style: TextStyle(color: AppColors.faint, fontSize: 11),
              ),
            ),
          ),
          const SizedBox(height: 20),
        ],
      ),
    );
  }

  String get _qualityLabel {
    final quality = _extractor.quality;
    return quality == AudioQuality.high
        ? 'high'
        : quality == AudioQuality.dataSaver
            ? 'saver'
            : 'auto';
  }

  Widget _sectionTitle(String title) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 8),
        child: Text(
          title,
          style: const TextStyle(
            color: AppColors.green,
            fontSize: 11,
            fontWeight: FontWeight.w900,
            letterSpacing: 1.2,
          ),
        ),
      );

  Widget _card({required Widget child}) => Container(
        margin: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(14),
        ),
        child: child,
      );
}
