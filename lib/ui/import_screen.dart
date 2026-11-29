import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/playlist.dart';
import '../services/audio_player_service.dart';
import '../services/import/import_models.dart';
import '../services/import/import_service.dart';
import '../services/import/playlist_fetcher.dart';
import '../services/import/track_matcher.dart';
import '../services/playlist_storage.dart';
import 'app_theme.dart';
import 'playlist_screen.dart';
import 'widgets/artwork.dart';

class ImportScreen extends StatefulWidget {
  final ImportService importService;
  final String? initialUrl;

  const ImportScreen({
    super.key,
    required this.importService,
    this.initialUrl,
  });

  @override
  State<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<ImportScreen> {
  int _step = 0;
  String? _stepError;
  ImportedPlaylist? _imported;
  Playlist? _savedPlaylist;
  List<MatchResult> _matches = <MatchResult>[];
  bool _loading = false;
  bool _disposed = false;
  bool _showHelp = false;
  bool _useTextPaste = false;

  final _urlController = TextEditingController();
  final _textController = TextEditingController();
  final _nameController = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (widget.initialUrl != null && widget.initialUrl!.isNotEmpty) {
      _urlController.text = widget.initialUrl!;
      _future = _onPaste();
    } else {
      _future = null;
    }
  }

  late Future<void>? _future;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_future != null) {
      _future!.whenComplete(() {
        if (!_disposed && mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _urlController.dispose();
    _textController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  //--------------------------------------------------------------------------
  // Step 1: Paste link
  //--------------------------------------------------------------------------

  Future<void> _onPaste() async {
    setState(() {
      _stepError = null;
      _loading = true;
    });

    try {
      if (_useTextPaste) {
        final text = _textController.text.trim();
        if (text.isEmpty) {
          throw const ImportException(
            'Please paste at least one song line.',
          );
        }
        final imported = _parseTextList(text);
        if (!_disposed && mounted) {
          setState(() {
            _imported = imported;
            _nameController.text = imported.name;
            _loading = false;
            _step = 1;
          });
        }
        return;
      }

      final raw = _urlController.text.trim();
      if (raw.isEmpty) {
        final clipboard = await Clipboard.getData('text/plain');
        final text = clipboard?.text;
        if (text != null && text.isNotEmpty) {
          _urlController.text = text;
        }
      }

      final url = await widget.importService.normaliseLink(_urlController.text);
      final playlist = await widget.importService.fetchPlaylist(url);

      if (!_disposed && mounted) {
        setState(() {
          _imported = playlist;
          _nameController.text = playlist.name;
          _loading = false;
          _step = 1;
        });
      }
    } catch (e) {
      if (!_disposed && mounted) {
        setState(() {
          _loading = false;
          _stepError = e.toString();
        });
      }
    }
  }

  ImportedPlaylist _parseTextList(String text) {
    final lines = text.split(RegExp(r'\r?\n'));
    final tracks = <ImportedTrack>[];
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      // Parse "Artist - Title" or "Title by Artist"
      final artistSeparator = RegExp(r'\s*[-–—]\s*');
      final bySeparator = RegExp(r'\s+by\s+', caseSensitive: false);
      String title;
      List<String> artists;
      if (artistSeparator.hasMatch(trimmed)) {
        final parts = trimmed.split(artistSeparator).take(2).toList();
        artists = [parts[0].trim()];
        title = parts[1].trim();
      } else if (bySeparator.hasMatch(trimmed)) {
        final parts = trimmed.split(bySeparator).take(2).toList();
        title = parts[0].trim();
        artists = [parts[1].trim()];
      } else {
        title = trimmed;
        artists = ['Unknown artist'];
      }
      tracks.add(ImportedTrack(
        title: title,
        artists: artists,
      ));
    }
    return ImportedPlaylist(
      source: 'manual',
      sourceId: 'manual',
      sourceUrl: 'manual://list',
      name: 'Imported Playlist',
      trackCount: tracks.length,
      tracks: tracks,
    );
  }

  //--------------------------------------------------------------------------
  // Step 2: Preview → Step 3: Matching
  //--------------------------------------------------------------------------

  Future<void> _onImport() async {
    if (_imported == null) return;

    setState(() {
      _loading = true;
      _stepError = null;
    });

    try {
      final matches = await widget.importService.matchTracks(
        _imported!.tracks,
        onProgress: (matched, total) {
          if (!_disposed && mounted) {
            setState(() {});
          }
        },
      );

      if (!_disposed && mounted) {
        setState(() {
          _matches = matches;
          _loading = false;
          _step = 2;
        });
      }
    } catch (e) {
      if (!_disposed && mounted) {
        setState(() {
          _loading = false;
          _stepError = e.toString();
        });
      }
    }
  }

  //--------------------------------------------------------------------------
  // Step 3: Review → Step 4: Save
  //--------------------------------------------------------------------------

  Future<void> _onSave() async {
    setState(() {
      _loading = true;
    });

    try {
      final saved = await widget.importService.savePlaylist(
        imported: _imported!,
        matches: _matches,
        playlistName: _nameController.text.trim().isNotEmpty
            ? _nameController.text.trim()
            : _imported!.name,
      );
      _savedPlaylist = saved;

      // Make the import immediately useful: put matched songs in Up Next.
      if (mounted) {
        final tracks = _matches
            .where((m) => m.match != null)
            .map((m) => m.match!)
            .toList();
        if (tracks.isNotEmpty) {
          context.read<AudioPlayerService>().queueAll(tracks);
        }
      }

      if (!_disposed && mounted) {
        setState(() {
          _loading = false;
          _step = 4; // 3 is Review; completion is the default case.
        });
      }
    } catch (e) {
      if (!_disposed && mounted) {
        setState(() {
          _loading = false;
          _stepError = e.toString();
        });
      }
    }
  }

  //--------------------------------------------------------------------------
  // Build
  //--------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.keyboard_arrow_down),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const Expanded(
                    child: Text('Import playlist', style: AppFont.heading),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            _stepIndicator(),
            Expanded(
              child: _loading
                  ? const Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(),
                          SizedBox(height: 12),
                          Text('Working…', style: AppFont.caption),
                        ],
                      ),
                    )
                  : _buildStepContent(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stepIndicator() {
    final steps = <String>['Paste link', 'Preview', 'Matching', 'Review & save'];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: List.generate(steps.length, (i) {
          final active = i <= _step;
          return Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: active ? AppColors.green : AppColors.highlight,
                    shape: BoxShape.circle,
                  ),
                  child: Center(
                    child: Text(
                      '${i + 1}',
                      style: TextStyle(
                        color: active ? Colors.black : AppColors.secondaryText,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  steps[i],
                  style: TextStyle(
                    color: active ? AppColors.text : AppColors.secondaryText,
                    fontSize: 10,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  ),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          );
        }),
      ),
    );
  }

  Widget _buildStepContent() {
    switch (_step) {
      case 0:
        return _stepPasteLink();
      case 1:
        return _stepPreview();
      case 2:
        return _stepMatching();
      case 3:
        return _stepReview();
      default:
        return _stepComplete();
    }
  }

  Widget _stepPasteLink() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 24),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Paste a playlist link or song list',
                style: AppFont.subtitle,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  ChoiceChip(
                    label: const Text('Link'),
                    selected: !_useTextPaste,
                    showCheckmark: false,
                    selectedColor: AppColors.text,
                    backgroundColor: AppColors.highlight,
                    side: BorderSide.none,
                    labelStyle: TextStyle(
                      fontFamily: AppFont.family,
                      fontSize: 11,
                      color: !_useTextPaste ? Colors.black : AppColors.secondaryText,
                      fontWeight: FontWeight.w600,
                    ),
                    onSelected: (_) => setState(() => _useTextPaste = false),
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: const Text('Song list'),
                    selected: _useTextPaste,
                    showCheckmark: false,
                    selectedColor: AppColors.text,
                    backgroundColor: AppColors.highlight,
                    side: BorderSide.none,
                    labelStyle: TextStyle(
                      fontFamily: AppFont.family,
                      fontSize: 11,
                      color: _useTextPaste ? Colors.black : AppColors.secondaryText,
                      fontWeight: FontWeight.w600,
                    ),
                    onSelected: (_) => setState(() => _useTextPaste = true),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_useTextPaste) ...[
                TextField(
                  controller: _textController,
                  decoration: const InputDecoration(
                    hintText: 'Paste one song per line\n(e.g. "Artist - Title")',
                    hintStyle: AppFont.caption,
                    border: UnderlineInputBorder(),
                    filled: true,
                    fillColor: AppColors.surface,
                  ),
                  style: const TextStyle(
                    fontFamily: AppFont.family,
                    color: AppColors.text,
                    fontSize: 14,
                  ),
                  maxLines: 6,
                  keyboardType: TextInputType.multiline,
                  onSubmitted: (_) => _onPaste(),
                ),
                const SizedBox(height: 12),
              ] else ...[
                TextField(
                  controller: _urlController,
                  decoration: const InputDecoration(
                    hintText: 'Paste a playlist link',
                    hintStyle: AppFont.caption,
                    border: UnderlineInputBorder(),
                    filled: true,
                    fillColor: AppColors.surface,
                  ),
                  style: const TextStyle(
                    fontFamily: AppFont.family,
                    color: AppColors.text,
                    fontSize: 14,
                  ),
                  onSubmitted: (_) => _onPaste(),
                ),
                const SizedBox(height: 12),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: GreenButton(
            label: 'Import',
            icon: Icons.import_export,
            onPressed: _onPaste,
          ),
        ),
        const SizedBox(height: 24),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Supported sources',
                style: AppFont.caption.copyWith(
                  color: AppColors.tertiaryText,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: const <Widget>[
                  _SourceChip(label: 'Spotify'),
                  _SourceChip(label: 'YouTube'),
                  _SourceChip(label: 'YouTube Music'),
                  _SourceChip(label: 'SoundCloud'),
                  _SourceChip(label: 'Deezer'),
                  _SourceChip(label: 'Apple Music'),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: InkWell(
            onTap: () => setState(() => _showHelp = !_showHelp),
            child: Row(
              children: [
                const Icon(
                  Icons.expand_more,
                  size: 18,
                  color: AppColors.secondaryText,
                ),
                const SizedBox(width: 6),
                Text(
                  _showHelp ? 'Hide instructions' : 'How do I get the link?',
                  style: AppFont.caption.copyWith(
                    color: AppColors.green,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_showHelp) ...[
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _helpItem('Spotify', 'Open playlist → ⋯ → Share → Copy link'),
                _helpItem(
                    'YouTube', 'Playlist must be Public → Share → Copy link'),
                _helpItem('SoundCloud', 'Open playlist → Share → Copy link'),
              ],
            ),
          ),
        ],
        if (_stepError != null) ...[
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              _stepError!,
              style: AppFont.caption.copyWith(
                color: AppColors.danger,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _helpItem(String source, String instruction) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$source: ',
            style: AppFont.caption.copyWith(
              color: AppColors.tertiaryText,
              fontWeight: FontWeight.w700,
            ),
          ),
          Expanded(
            child: Text(
              instruction,
              style: AppFont.caption,
            ),
          ),
        ],
      ),
    );
  }

  Widget _stepPreview() {
    final p = _imported!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 16),
        if (p.coverUrl != null && p.coverUrl!.isNotEmpty)
          Center(
            child: CachedArtwork(
              url: p.coverUrl!,
              size: 120,
              radius: 12,
            ),
          ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                p.name,
                style: AppFont.title.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              if (p.owner != null && p.owner!.isNotEmpty)
                Text(
                  'By ${p.owner}',
                  style: AppFont.caption,
                ),
              const SizedBox(height: 8),
              Text(
                '${p.trackCount} songs',
                style: AppFont.subtitle,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: TextField(
            controller: _nameController,
            decoration: const InputDecoration(
              hintText: 'Playlist name',
              border: UnderlineInputBorder(),
              filled: true,
              fillColor: AppColors.surface,
            ),
            style: const TextStyle(
              fontFamily: AppFont.family,
              color: AppColors.text,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(height: 24),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: GreenButton(
            label: 'Import ${p.trackCount} songs',
            icon: Icons.import_export,
            onPressed: _onImport,
          ),
        ),
        if (_stepError != null) ...[
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              _stepError!,
              style: AppFont.caption.copyWith(
                color: AppColors.danger,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _stepMatching() {
    final matched = _matches.where((m) => m.isMatched).length;
    final total = _matches.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Matching songs',
                    style: AppFont.subtitle,
                  ),
                  Text(
                    '$matched / $total',
                    style: AppFont.caption,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: total > 0 ? matched / total : 0,
                  minHeight: 6,
                  backgroundColor: AppColors.highlight,
                  valueColor:
                      const AlwaysStoppedAnimation<Color>(AppColors.green),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: _matches.length,
            itemBuilder: (context, index) {
              final m = _matches[index];
              return _matchRow(m);
            },
          ),
        ),
      ],
    );
  }

  Widget _matchRow(MatchResult m) {
    Color statusColor;
    IconData statusIcon;
    String statusText;
    if (m.isMatched) {
      statusColor = AppColors.green;
      statusIcon = Icons.check_circle;
      statusText = 'Matched';
    } else if (m.needsReview) {
      statusColor = Colors.amber;
      statusIcon = Icons.help;
      statusText = 'Review';
    } else {
      statusColor = AppColors.danger;
      statusIcon = Icons.remove_circle;
      statusText = 'Not found';
    }

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 0, vertical: 4),
      leading: CachedArtwork(
        url: m.source.sourceUrl,
        size: 40,
        radius: 4,
      ),
      title: Text(
        m.source.title,
        style: AppFont.rowTitle.copyWith(
          fontWeight: FontWeight.w600,
          color: AppColors.text,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        m.source.primaryArtist,
        style: AppFont.caption,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (m.match != null)
            Text(
              '${m.score.toInt()}%',
              style: AppFont.caption.copyWith(
                color: statusColor,
                fontWeight: FontWeight.w700,
              ),
            ),
          Icon(
            statusIcon,
            size: 18,
            color: statusColor,
          ),
          if (m.needsReview || m.notFound) const SizedBox(width: 6),
          if (m.needsReview || m.notFound)
            Text(
              statusText,
              style: AppFont.caption.copyWith(
                color: statusColor,
                fontSize: 9,
              ),
            ),
        ],
      ),
      onTap: m.needsReview ? () => _openPicker(m) : null,
    );
  }

  void _openPicker(MatchResult m) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Alternative picker coming soon'),
      ),
    );
  }

  Widget _stepReview() {
    final matched = _matches.where((m) => m.isMatched).length;
    final reviewCount = _matches.where((m) => m.needsReview).length;
    final notFoundCount = _matches.where((m) => m.notFound).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Review & save',
                style: AppFont.title.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _summaryChip('Matched', matched, AppColors.green),
                  _summaryChip('Review', reviewCount, Colors.amber),
                  _summaryChip('Not found', notFoundCount, AppColors.danger),
                ],
              ),
              const SizedBox(height: 24),
              Text(
                'Playlist name',
                style: AppFont.caption,
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _nameController,
                decoration: const InputDecoration(
                  border: UnderlineInputBorder(),
                  filled: true,
                  fillColor: AppColors.surface,
                ),
                style: const TextStyle(
                  fontFamily: AppFont.family,
                  color: AppColors.text,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
        const Spacer(),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: GreenButton(
            label: 'Save playlist',
            icon: Icons.save,
            onPressed: _onSave,
          ),
        ),
        if (_stepError != null) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              _stepError!,
              style: AppFont.caption.copyWith(
                color: AppColors.danger,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _stepComplete() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.check_circle,
            size: 64,
            color: AppColors.green,
          ),
          const SizedBox(height: 16),
          Text(
            'Playlist imported',
            style: AppFont.title,
          ),
          const SizedBox(height: 8),
          Text(
            '${_matches.where((m) => m.isMatched).length} songs added.',
            style: AppFont.caption,
          ),
          const SizedBox(height: 24),
          if (_savedPlaylist != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: GreenButton(
                label: 'Open playlist',
                icon: Icons.playlist_play,
                onPressed: () {
                  final playlist = _savedPlaylist;
                  if (playlist == null) return;
                  Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => PlaylistScreen(
                        playlistId: playlist.id,
                        importService: widget.importService,
                        storage: context.read<PlaylistStorage>(),
                      ),
                    ),
                  );
                },
              ),
            ),
          GreenButton(
            label: 'Done',
            icon: Icons.done,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  Widget _summaryChip(String label, int count, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$count',
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: AppFont.caption.copyWith(
              color: AppColors.secondaryText,
            ),
          ),
        ],
      ),
    );
  }
}

class _SourceChip extends StatelessWidget {
  final String label;

  const _SourceChip({required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.highlight,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: AppFont.caption.copyWith(
          color: AppColors.secondaryText,
          fontSize: 11,
        ),
      ),
    );
  }
}

class GreenButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback onPressed;

  const GreenButton({
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return ElevatedButton(
      onPressed: onPressed,
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.green,
        foregroundColor: Colors.black,
        padding: const EdgeInsets.symmetric(vertical: 12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 8),
          Text(
            label,
            style: const TextStyle(
              fontFamily: 'Montserrat',
              fontWeight: FontWeight.w700,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }
}
