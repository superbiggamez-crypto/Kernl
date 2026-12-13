// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/history_entry.dart';
import '../models/playlist.dart';
import '../models/track.dart';
import '../services/audio_player_service.dart';
import '../services/history_manager.dart';
import '../services/import/import_service.dart';
import '../services/playlist_storage.dart';
import 'app_theme.dart';
import 'import_screen.dart';
import 'playlist_screen.dart';
import 'widgets/kernl_logo.dart';
import 'widgets/track_tile.dart';

class LibraryScreen extends StatefulWidget {
  final ImportService importService;
  final ValueChanged<Track> onOpenArtist;

  const LibraryScreen({
    super.key,
    required this.importService,
    required this.onOpenArtist,
  });

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  final _history = HistoryManager.instance;
  List<PlayHistoryEntry> _entries = <PlayHistoryEntry>[];
  List<Playlist> _playlists = <Playlist>[];
  bool _loaded = false;
  bool _recentOnly = true;
  bool _showPlaylists = false;

  static Track _track(PlayHistoryEntry entry) => Track(
        id: entry.id,
        source: entry.source,
        title: entry.title,
        artist: entry.artist,
        artworkUrl: entry.artworkUrl,
        duration: Duration(seconds: entry.durationSeconds),
      );

  @override
  void initState() {
    super.initState();
    _history.addListener(_refreshHistory);
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _history.removeListener(_refreshHistory);
    super.dispose();
  }

  void _refreshHistory() {
    if (!mounted || !_history.isLoaded) return;
    setState(() {
      _entries = _history.entries;
      _loaded = true;
    });
  }

  Future<void> _load() async {
    final storage = context.read<PlaylistStorage>();
    final entries = await _history.getHistory();
    await storage.ensureLoaded();
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _playlists = storage.playlists;
      _loaded = true;
    });
  }

  void _play(Track track) {
    HapticFeedback.lightImpact();
    final player = context.read<AudioPlayerService>();
    unawaited(
      player.playNow(
        track,
        context: _entries.map(_track).toList(),
      ),
    );
  }

  Future<void> _openImport() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ImportScreen(
          importService: widget.importService,
        ),
      ),
    );
    if (!mounted) return;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final shown = _recentOnly ? _entries.take(40).toList() : _entries;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text('Your Library', style: AppFont.heading),
                  ),
                  IconButton(
                    tooltip: 'Import playlist',
                    icon: const Icon(Icons.import_export),
                    onPressed: _openImport,
                  ),
                  if (_entries.isNotEmpty)
                    IconButton(
                      tooltip: 'Clear history',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () async {
                        await _history.clearHistory();
                        if (!mounted) return;
                        setState(() => _entries = <PlayHistoryEntry>[]);
                      },
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  ChoiceChip(
                    label: const Text('Recently played'),
                    selected: _recentOnly,
                    showCheckmark: false,
                    selectedColor: AppColors.text,
                    backgroundColor: AppColors.highlight,
                    side: BorderSide.none,
                    labelStyle: TextStyle(
                      fontFamily: AppFont.family,
                      fontSize: 11,
                      color:
                          _recentOnly ? Colors.black : AppColors.secondaryText,
                      fontWeight: FontWeight.w600,
                    ),
                    onSelected: (_) => setState(() => _recentOnly = true),
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: const Text('History'),
                    selected: !_recentOnly,
                    showCheckmark: false,
                    selectedColor: AppColors.text,
                    backgroundColor: AppColors.highlight,
                    side: BorderSide.none,
                    labelStyle: TextStyle(
                      fontFamily: AppFont.family,
                      fontSize: 11,
                      color:
                          !_recentOnly ? Colors.black : AppColors.secondaryText,
                      fontWeight: FontWeight.w600,
                    ),
                    onSelected: (_) => setState(() => _recentOnly = false),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            if (_playlists.isNotEmpty)
              SizedBox(
                height: 56,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _playlists.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, index) {
                    final playlist = _playlists[index];
                    return ActionChip(
                      avatar: const Icon(Icons.playlist_play, size: 18),
                      label: Text(
                        playlist.name,
                        style: const TextStyle(
                          fontFamily: AppFont.family,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      backgroundColor: AppColors.highlight,
                      side: BorderSide.none,
                      onPressed: () {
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
                    );
                  },
                ),
              ),
            const SizedBox(height: 8),
            Expanded(
              child: !_loaded || shown.isEmpty
                  ? EmptyState(
                      logo: KernlLogo(size: 80, rounded: false),
                      title: 'Nothing here yet',
                      message: 'Songs you play will collect in Your Library.',
                    )
                  : Consumer<AudioPlayerService>(
                      builder: (context, player, _) {
                        return ListView.builder(
                          key: const PageStorageKey<String>('library_list'),
                          padding: const EdgeInsets.only(bottom: 110),
                          itemCount: shown.length,
                          itemBuilder: (context, index) {
                            final track = _track(shown[index]);
                            return TrackTile(
                              track: track,
                              isCurrent: player.isCurrent(track),
                              isQueued: player.isQueued(track),
                              onTap: () => _play(track),
                              onPlayNow: () => _play(track),
                              onPlayNext: () => player.queueNext(track),
                              onAddToQueue: () => player.enqueue(track),
                              onOpenArtist: track.source == 'youtube'
                                  ? () => widget.onOpenArtist(track)
                                  : null,
                            );
                          },
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
