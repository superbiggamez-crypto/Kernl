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
  final _searchController = TextEditingController();
  String _searchQuery = '';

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
    _searchController.dispose();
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

  Future<void> _playLikedSongs() async {
    if (_likedTracks.isEmpty) return;
    HapticFeedback.lightImpact();
    try {
      await context.read<AudioPlayerService>().playNow(
            _likedTracks.first,
            context: _likedTracks,
          );
    } catch (error, stackTrace) {
      debugPrint('Could not play liked songs: $error\n$stackTrace');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not play liked songs.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final collection = _showLikedSongs
        ? _likedTracks
        : _recentOnly
            ? _entries.take(40).map(_track).toList()
            : _entries.map(_track).toList();
    final query = _searchQuery.trim().toLowerCase();
    final shown = query.isEmpty
        ? collection
        : collection.where((track) {
            return track.displayTitle.toLowerCase().contains(query) ||
                track.displayArtist.toLowerCase().contains(query);
          }).toList();

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Your Library', style: AppFont.heading),
                        const SizedBox(height: 3),
                        Text(
                          '${_likedTracks.length} liked · ${_entries.length} plays',
                          style: AppFont.caption,
                        ),
                      ],
                    ),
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
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: _LikedSongsCard(
                count: _likedTracks.length,
                selected: _showLikedSongs,
                onTap: () => setState(() => _showLikedSongs = true),
                onPlay: _likedTracks.isEmpty
                    ? null
                    : () => unawaited(_playLikedSongs()),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: TextField(
                controller: _searchController,
                onChanged: (value) => setState(() => _searchQuery = value),
                textInputAction: TextInputAction.search,
                style: AppFont.subtitle.copyWith(color: AppColors.text),
                decoration: InputDecoration(
                  hintText: 'Filter your library',
                  hintStyle: AppFont.subtitle.copyWith(
                    color: AppColors.tertiaryText,
                  ),
                  prefixIcon: const Icon(
                    Icons.search,
                    color: AppColors.secondaryText,
                  ),
                  suffixIcon: _searchQuery.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear filter',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _searchQuery = '');
                          },
                        ),
                  filled: true,
                  fillColor: AppColors.highlight,
                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    borderSide: BorderSide.none,
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    borderSide: BorderSide.none,
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    borderSide: const BorderSide(
                      color: AppColors.secondaryText,
                    ),
                  ),
                ),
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
                          title: query.isNotEmpty
                              ? 'No matches'
                              : _showLikedSongs
                                  ? 'No liked songs yet'
                                  : 'Nothing here yet',
                          message: query.isNotEmpty
                              ? 'Try another song title or artist.'
                              : _showLikedSongs
                                  ? 'Tap the heart on a song to save it here.'
                                  : 'Songs you play will collect in Your Library.',
                        )
                      : Consumer<AudioPlayerService>(
                          builder: (context, player, _) {
                            return Column(
                              children: [
                                if (query.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      16,
                                      4,
                                      16,
                                      4,
                                    ),
                                    child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: Text(
                                        '${shown.length} matching songs',
                                        style: AppFont.caption,
                                      ),
                                    ),
                                  ),
                                Expanded(
                                  child: ListView.builder(
                                    key: const PageStorageKey<String>(
                                      'library_list',
                                    ),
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
                                        onPlayNext: () =>
                                            player.queueNext(track),
                                        onAddToQueue: () =>
                                            player.enqueue(track),
                                        onOpenArtist: track.source == 'youtube'
                                            ? () => widget.onOpenArtist(track)
                                            : null,
                                      );
                                    },
                                  ),
                                ),
                              ],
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

class _LikedSongsCard extends StatelessWidget {
  const _LikedSongsCard({
    required this.count,
    required this.selected,
    required this.onTap,
    required this.onPlay,
  });

  final int count;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(16);
    return Material(
      color: Colors.transparent,
      borderRadius: radius,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        child: Ink(
          height: 82,
          decoration: BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: selected
                  ? const [Color(0xFF553EA8), Color(0xFF30265A)]
                  : const [Color(0xFF43367F), Color(0xFF27213F)],
            ),
          ),
          child: Row(
            children: [
              const SizedBox(width: 14),
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.13),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.favorite_rounded,
                  color: Colors.white,
                  size: 25,
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Liked Songs', style: AppFont.rowTitle),
                    const SizedBox(height: 4),
                    Text(
                      '$count ${count == 1 ? 'song' : 'songs'} saved',
                      style: AppFont.caption.copyWith(
                        color: Colors.white.withValues(alpha: 0.74),
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: count == 0 ? 'No liked songs yet' : 'Play liked songs',
                onPressed: onPlay,
                icon: Icon(
                  Icons.play_circle_fill_rounded,
                  size: 34,
                  color: onPlay == null
                      ? Colors.white.withValues(alpha: 0.35)
                      : Colors.white,
                ),
              ),
              const SizedBox(width: 6),
            ],
          ),
        ),
      ),
    );
  }
}
