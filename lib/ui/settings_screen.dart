import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/extractor_service.dart';
import '../services/history_manager.dart';
import '../services/temp_file_manager.dart';
import 'app_theme.dart';

/// Settings screen — grouped, compact, and consistent with the new shell.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final ExtractorService _extractor;
  late final TempFileManager _tempFiles;
  late final HistoryManager _history;

  final _clientIdController = TextEditingController();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _extractor = context.read<ExtractorService>();
    _tempFiles = context.read<TempFileManager>();
    _history = context.read<HistoryManager>();
    _clientIdController.text = _extractor.soundCloudClientId;
  }

  @override
  void dispose() {
    _clientIdController.dispose();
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: 100),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 4),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Settings',
                      style: TextStyle(
                        color: AppColors.text,
                        fontSize: 28,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.8,
                      ),
                    ),
                  ),
                  const BrandMark(size: 36),
                ],
              ),
            ),

            const SectionHeader(title: 'AUDIO'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: KernlCard(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.equalizer, color: AppColors.green),
                  title: const Text(
                    'Audio quality',
                    style: TextStyle(
                        color: AppColors.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w700),
                  ),
                  subtitle: const Text(
                    'Auto picks the best AAC / m4a stream',
                    style: TextStyle(color: AppColors.muted, fontSize: 11),
                  ),
                  trailing: DropdownButton<String>(
                    dropdownColor: AppColors.surfaceRaised,
                    underline: const SizedBox.shrink(),
                    value: _qualityLabel,
                    items: const [
                      DropdownMenuItem(value: 'auto', child: Text('Auto')),
                      DropdownMenuItem(value: 'high', child: Text('High')),
                      DropdownMenuItem(
                          value: 'saver', child: Text('Data Saver')),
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
            ),

            const SectionHeader(title: 'SOUNDCLOUD'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: KernlCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.cloud, color: AppColors.green, size: 20),
                        SizedBox(width: 10),
                        Text(
                          'Client ID override',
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
                      'Leave blank to auto-detect the current public ID.',
                      style: TextStyle(color: AppColors.muted, fontSize: 11),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _clientIdController,
                      style: const TextStyle(
                          color: AppColors.text, fontSize: 12),
                      decoration: InputDecoration(
                        hintText: 'client_id',
                        hintStyle: const TextStyle(color: AppColors.faint),
                        filled: true,
                        fillColor: AppColors.surfaceLight,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 12),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: const BorderSide(color: AppColors.divider),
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
                      child: PillButton(
                        label: 'SAVE',
                        icon: Icons.check,
                        filled: true,
                        compact: true,
                        onPressed: _saveClientId,
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SectionHeader(title: 'STORAGE'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: KernlCard(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.delete_sweep,
                          color: Color(0xFFFF8A80)),
                      title: const Text('Clear temporary files',
                          style: TextStyle(
                              color: AppColors.text,
                              fontSize: 14,
                              fontWeight: FontWeight.w700)),
                      subtitle: const Text('Delete cached playback files',
                          style: TextStyle(
                              color: AppColors.muted, fontSize: 11)),
                      onTap: _clearTempFiles,
                    ),
                    const Divider(height: 1, color: AppColors.divider),
                    ListTile(
                      leading: const Icon(Icons.history,
                          color: Color(0xFFFF8A80)),
                      title: const Text('Clear play history',
                          style: TextStyle(
                              color: AppColors.text,
                              fontSize: 14,
                              fontWeight: FontWeight.w700)),
                      subtitle: const Text(
                          'Reset jump-back-in and learning data',
                          style: TextStyle(
                              color: AppColors.muted, fontSize: 11)),
                      onTap: _clearHistory,
                    ),
                  ],
                ),
              ),
            ),

            const SectionHeader(title: 'ABOUT'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: KernlCard(
                child: Row(
                  children: const [
                    BrandMark(size: 44),
                    SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Kernl 2.0',
                            style: TextStyle(
                              color: AppColors.text,
                              fontSize: 15,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          SizedBox(height: 3),
                          Text(
                            'Ad-free YouTube Music + SoundCloud player',
                            style: TextStyle(
                              color: AppColors.muted,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      'v1.0',
                      style: TextStyle(color: AppColors.faint, fontSize: 11),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 20),
          ],
        ),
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
}
