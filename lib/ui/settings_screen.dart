import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/extractor_service.dart';
import '../services/history_manager.dart';
import '../services/temp_file_manager.dart';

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

  final _clientIdController = TextEditingController();
  // ignore: prefer_final_fields
  bool _loadingClientId = false;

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

  Future<void> _clearTempFiles() async {
    await _tempFiles.clearAllTempFiles();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Temporary files cleared')),
    );
  }

  Future<void> _clearHistory() async {
    await _history.clearHistory();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Play history cleared')),
    );
  }

  void _saveClientId() {
    _extractor.soundCloudClientId = _clientIdController.text.trim();
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
            _extractor.soundCloudClientId.isEmpty
                ? 'Client ID cleared'
                : 'Client ID saved'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings'), backgroundColor: Colors.black),
      backgroundColor: Colors.black,
      body: ListView(
        children: [
          const SizedBox(height: 16),
          _sectionTitle('Audio'),
          ListTile(
            title: const Text('Audio quality',
                style: TextStyle(color: Colors.white)),
            subtitle: const Text('Preferred stream format (auto = best AAC/m4a)',
                style: TextStyle(color: Colors.grey)),
            trailing: DropdownButton<String>(
              dropdownColor: const Color(0xFF1A1A1A),
              value: _qualityLabel,
              items: const [
                DropdownMenuItem(value: 'auto', child: Text('Auto (best AAC)')),
                DropdownMenuItem(value: 'high', child: Text('Highest bitrate')),
                DropdownMenuItem(value: 'saver', child: Text('Data Saver')),
              ],
              onChanged: (v) {
                final q = v == 'high'
                    ? AudioQuality.high
                    : v == 'saver'
                        ? AudioQuality.dataSaver
                        : AudioQuality.auto;
                _extractor.quality = q;
              },
            ),
          ),
          const Divider(),

          _sectionTitle('SoundCloud'),
          ListTile(
            title: const Text('SoundCloud Client ID (optional override)',
                style: TextStyle(color: Colors.white)),
            subtitle: const Text('Kernl auto-detects this. Leave blank unless detection fails.',
                style: TextStyle(color: Colors.grey)),
            trailing: SizedBox(
              width: 200,
              child: TextField(
                controller: _clientIdController,
                style: const TextStyle(color: Colors.white, fontSize: 12),
                decoration: const InputDecoration(
                  hintText: 'client_id',
                  hintStyle: TextStyle(color: Colors.grey),
                  isDense: true,
                ),
              ),
            ),
          ),
          ListTile(
            title: Text(_loadingClientId ? 'Saving...' : 'Save Client ID',
                style: const TextStyle(color: Colors.blueAccent)),
            onTap: _loadingClientId ? null : _saveClientId,
          ),
          const ListTile(
            title: Text('How to get SoundCloud Client ID',
                style: TextStyle(color: Colors.white, fontSize: 13)),
            subtitle: Text('1. Open soundcloud.com in browser\n2. Open any song page\n3. Open DevTools (F12) → Network\n4. Play the song\n5. Look for a request with ?client_id= in URL\n6. Copy the client_id value',
                style: TextStyle(color: Colors.grey, fontSize: 11)),
            onTap: null,
          ),
          const Divider(),

          _sectionTitle('Storage'),
          ListTile(
            title: const Text('Clear temporary files',
                style: TextStyle(color: Colors.redAccent)),
            subtitle: const Text('Delete all cached playback files',
                style: TextStyle(color: Colors.grey)),
            onTap: _clearTempFiles,
          ),
          ListTile(
            title: const Text('Clear play history',
                style: TextStyle(color: Colors.redAccent)),
            subtitle: const Text('Reset Smart DJ learning data',
                style: TextStyle(color: Colors.grey)),
            onTap: _clearHistory,
          ),
          const Divider(),

          _sectionTitle('About'),
          const ListTile(
            title: Text('Kernl 2.0', style: TextStyle(color: Colors.white)),
            subtitle: Text('Personal ad-free music player — YouTube Music + SoundCloud',
                style: TextStyle(color: Colors.grey)),
            trailing: Text('v1.0'),
          ),
        ],
      ),
    );
  }

  String get _qualityLabel {
    final q = _extractor.quality;
    return q == AudioQuality.high
        ? 'high'
        : q == AudioQuality.dataSaver
            ? 'saver'
            : 'auto';
  }

  Widget _sectionTitle(String title) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Text(title,
            style: const TextStyle(
                color: Colors.grey, fontSize: 12, fontWeight: FontWeight.w600)),
      );
}
