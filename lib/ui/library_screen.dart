// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/history_entry.dart';
import '../models/track.dart';
import '../services/audio_player_service.dart';
import '../services/history_manager.dart';
import '../services/import/import_service.dart';
import '../services/playlist_storage.dart';
import 'app_theme.dart';
import 'import_screen.dart';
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
  late final PlaylistStorage _playlistStorage;
  List<PlayHistoryEntry> _entries = <PlayHistoryEntry>[];
  List<Track> _likedTracks = <Track>[];
  bool _loaded = false;
  bool _likedLoaded = false;
  bool _recentOnly = true;
  bool _showLikedSongs = false;
  int _likedRefreshGeneration = 0;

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
    _playlistStorage = context.read<PlaylistStorage>();
    _playlistStorage.addListener(_refreshLikedSongs);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
      _loadLikedSongs();
    });
  }

  @override
  void dispose() {
    _history.removeListener(_refreshHistory);
    _playlistStorage.removeListener(_refreshLikedSongs);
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
    final entries = await _history.getHistory();
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _loaded = true;
    });
  }

  void _refreshLikedSongs() => unawaited(_loadLikedSongs());

  Future<void> _loadLikedSongs() async {
    final generation = ++_likedRefreshGeneration;
    try {
      final tracks = await _playlistStorage.getLikedSongs();
      if (!mounted || generation != _likedRefreshGeneration) return;
      setState(() {
        _likedTracks = tracks;
        _likedLoaded = true;
      });
    } catch (error, stackTrace) {
      if (!mounted || generation != _likedRefreshGeneration) return;
      debugPrint('Could not load liked songs: $error\n$stackTrace');
      setState(() => _likedLoaded = true);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not load liked songs.')),
      );
    }
  }

  void _play(Track track, {List<Track>? contextTracks}) {
    HapticFeedback.lightImpact();
    final player = context.read<AudioPlayerService>();
    unawaited(
      player.playNow(
        track,
        context: contextTracks ?? _entries.map(_track).toList(),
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
    final shown = _showLikedSongs
        ? _likedTracks
        : _recentOnly
            ? _entries.take(40).map(_track).toList()
            : _entries.map(_track).toList();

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
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    ChoiceChip(
                      label: const Text('Recently played'),
                      selected: !_showLikedSongs && _recentOnly,
                      showCheckmark: false,
                      selectedColor: AppColors.text,
                      backgroundColor: AppColors.highlight,
                      side: BorderSide.none,
                      labelStyle: TextStyle(
                        fontFamily: AppFont.family,
                        fontSize: 11,
                        color: !_showLikedSongs && _recentOnly
                            ? Colors.black
                            : AppColors.secondaryText,
                        fontWeight: FontWeight.w600,
                      ),
                      onSelected: (_) => setState(() {
                        _showLikedSongs = false;
                        _recentOnly = true;
                      }),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      label: const Text('History'),
                      selected: !_showLikedSongs && !_recentOnly,
                      showCheckmark: false,
                      selectedColor: AppColors.text,
                      backgroundColor: AppColors.highlight,
                      side: BorderSide.none,
                      labelStyle: TextStyle(
                        fontFamily: AppFont.family,
                        fontSize: 11,
                        color: !_showLikedSongs && !_recentOnly
                            ? Colors.black
                            : AppColors.secondaryText,
                        fontWeight: FontWeight.w600,
                      ),
                      onSelected: (_) => setState(() {
                        _showLikedSongs = false;
                        _recentOnly = false;
                      }),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      label: const Text('Liked Songs'),
                      selected: _showLikedSongs,
                      showCheckmark: false,
                      selectedColor: AppColors.text,
                      backgroundColor: AppColors.highlight,
                      side: BorderSide.none,
                      labelStyle: TextStyle(
                        fontFamily: AppFont.family,
                        fontSize: 11,
                        color: _showLikedSongs
                            ? Colors.black
                            : AppColors.secondaryText,
                        fontWeight: FontWeight.w600,
                      ),
                      onSelected: (_) => setState(() => _showLikedSongs = true),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: !_loaded || (_showLikedSongs && !_likedLoaded)
                  ? const Center(child: CircularProgressIndicator())
                  : shown.isEmpty
                      ? EmptyState(
                          logo: KernlLogo(size: 80, rounded: false),
                          title: _showLikedSongs
                              ? 'No liked songs yet'
                              : 'Nothing here yet',
                          message: _showLikedSongs
                              ? 'Tap the heart on a song to save it here.'
                              : 'Songs you play will collect in Your Library.',
                        )
                      : Consumer<AudioPlayerService>(
                          builder: (context, player, _) {
                            return ListView.builder(
                              key: const PageStorageKey<String>('library_list'),
                              padding: const EdgeInsets.only(bottom: 110),
                              itemCount: shown.length,
                              itemBuilder: (context, index) {
                                final track = shown[index];
                                return TrackTile(
                                  track: track,
                                  isCurrent: player.isCurrent(track),
                                  isQueued: player.isQueued(track),
                                  onTap: () =>
                                      _play(track, contextTracks: shown),
                                  onPlayNow: () =>
                                      _play(track, contextTracks: shown),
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
