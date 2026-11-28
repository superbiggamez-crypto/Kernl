import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/track.dart';
import '../services/audio_player_service.dart';
import '../services/extractor_service.dart';
import 'app_theme.dart';
import 'video_player_screen.dart';

/// Search screen with two sides:
///   LEFT  → VIDEOS you can watch
///   RIGHT → SONGS only (audio, no music videos) you can listen to
class SearchScreen extends StatefulWidget {
  /// When Home sends a quick-search term, this screen seeds and runs it.
  final String seed;

  const SearchScreen({super.key, this.seed = ''});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;
  int _searchGeneration = 0;

  /// 0 = VIDEOS (left), 1 = SONGS (right).
  int _tab = 1;

  List<Track> _videos = [];
  List<Track> _songs = [];
  bool _isSearching = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.seed.isNotEmpty) {
      _controller.text = widget.seed;
      WidgetsBinding.instance.addPostFrameCallback((_) => _search(widget.seed));
    }
  }

  @override
  void didUpdateWidget(covariant SearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.seed != oldWidget.seed && widget.seed.isNotEmpty) {
      _debounce?.cancel();
      _controller.text = widget.seed;
      setState(() => _tab = 1);
      _search(widget.seed);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onSearchChanged(String query) {
    _debounce?.cancel();
    setState(() {
      _error = null;
      if (query.trim().isEmpty) {
        _videos = [];
        _songs = [];
        _isSearching = false;
      }
    });
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (query.trim().isNotEmpty) _search(query);
    });
  }

  Future<void> _search(String query) async {
    final generation = ++_searchGeneration;
    setState(() {
      _isSearching = true;
      _error = null;
    });

    final extractor = context.read<ExtractorService>();
    try {
      final results = await extractor.searchAll(query);
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _videos =
            results.where((track) => track.source == 'youtube').toList();
        _songs = results.where(extractor.isSongTrack).toList();
        _isSearching = false;
        if (_videos.isEmpty && _songs.isEmpty) {
          _error = 'No results found. Try another search.';
        }
      });
    } catch (e) {
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _isSearching = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _playNow(Track track) async {
    final player = context.read<AudioPlayerService>();
    try {
      await player.playNow(track, context: _songs);
      if (!mounted) return;
      _toast('Playing ${track.title}', green: true);
    } catch (e) {
      if (!mounted) return;
      _toast('Playback failed: $e');
    }
  }

  /// Normal tap: play when idle, add to Up Next while music is running.
  Future<void> _playOrEnqueue(Track track) async {
    final player = context.read<AudioPlayerService>();
    if (player.isCurrent(track)) return;

    if (player.isPlaying) {
      player.enqueue(track, excluding: player.currentTrack);
      _toast('Added to queue: ${track.title}', green: true);
      return;
    }
    await _playNow(track);
  }

  Future<void> _playAll() async {
    if (_songs.isEmpty) return;
    await _playNow(_songs.first);
  }

  void _queueAll() {
    final player = context.read<AudioPlayerService>();
    player.queueAll(_songs, excluding: player.currentTrack);
    _toast('${_songs.length} songs added to queue', green: true);
  }

  void _watch(Track track) {
    final extractor = context.read<ExtractorService>();
    final player = context.read<AudioPlayerService>();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => VideoPlayerScreen(
          track: track,
          extractor: extractor,
          mainPlayer: player,
        ),
      ),
    );
  }

  void _toast(String message, {bool green = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: green ? AppColors.greenDark : AppColors.danger,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  Widget _segment({
    required int index,
    required IconData icon,
    required String label,
    required int count,
  }) {
    final active = _tab == index;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.pill),
        onTap: () => setState(() => _tab = index),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 11),
          decoration: BoxDecoration(
            color: active ? AppColors.green : AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(AppRadius.pill),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon,
                  size: 15,
                  color: active ? Colors.black : AppColors.muted),
              const SizedBox(width: 7),
              Text(
                label,
                style: TextStyle(
                  color: active ? Colors.black : AppColors.muted,
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '$count',
                style: TextStyle(
                  color: active ? Colors.black54 : AppColors.faint,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<AudioPlayerService>();
    final isVideos = _tab == 0;
    final list = isVideos ? _videos : _songs;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 0),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Search',
                      style: TextStyle(
                        color: AppColors.text,
                        fontSize: 28,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.8,
                      ),
                    ),
                  ),
                  if (_controller.text.isNotEmpty)
                    IconButton(
                      icon: const Icon(Icons.close, color: AppColors.muted),
                      onPressed: () {
                        _debounce?.cancel();
                        _searchGeneration++;
                        _controller.clear();
                        _focus.unfocus();
                        _onSearchChanged('');
                      },
                    ),
                ],
              ),
            ),

            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
              child: TextField(
                controller: _controller,
                focusNode: _focus,
                style: const TextStyle(color: AppColors.text, fontSize: 15),
                decoration: InputDecoration(
                  hintText: 'Search songs, artists or videos…',
                  hintStyle: const TextStyle(color: AppColors.faint),
                  prefixIcon: const Icon(Icons.search, color: AppColors.green),
                  filled: true,
                  fillColor: AppColors.surfaceLight,
                  contentPadding: const EdgeInsets.symmetric(vertical: 15),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    borderSide: const BorderSide(color: AppColors.divider),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    borderSide:
                        const BorderSide(color: AppColors.green, width: 2),
                  ),
                ),
                onChanged: _onSearchChanged,
                onSubmitted: (value) {
                  _debounce?.cancel();
                  if (value.trim().isNotEmpty) _search(value);
                },
              ),
            ),

            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Row(
                children: [
                  _segment(
                    index: 0,
                    icon: Icons.play_circle_fill,
                    label: 'VIDEOS',
                    count: _videos.length,
                  ),
                  const SizedBox(width: 8),
                  _segment(
                    index: 1,
                    icon: Icons.audiotrack,
                    label: 'SONGS',
                    count: _songs.length,
                  ),
                ],
              ),
            ),

            if (!isVideos && _songs.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: PillButton(
                        label: 'PLAY ALL',
                        icon: Icons.play_arrow,
                        filled: true,
                        onPressed: _playAll,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: PillButton(
                        label: 'QUEUE ALL',
                        icon: Icons.queue_music,
                        onPressed: _queueAll,
                      ),
                    ),
                  ],
                ),
              ),

            if (_isSearching)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation(AppColors.green),
                      ),
                    ),
                    SizedBox(width: 10),
                    Text('Finding music…',
                        style:
                            TextStyle(color: AppColors.muted, fontSize: 12)),
                  ],
                ),
              ),

            if (_error != null && !_isSearching)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.danger.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _error!,
                    style: const TextStyle(
                        color: AppColors.danger, fontSize: 12),
                  ),
                ),
              ),

            Expanded(
              child: list.isEmpty && !_isSearching
                  ? _emptyState(isVideos)
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(10, 8, 10, 100),
                      itemCount: list.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 2),
                      itemBuilder: (context, index) {
                        final track = list[index];
                        final current = !isVideos && player.isCurrent(track);
                        final queued = !isVideos && player.isQueued(track);
                        final badge = current
                            ? 'PLAYING'
                            : queued
                                ? 'QUEUED'
                                : null;

                        return InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => isVideos
                              ? _watch(track)
                              : _playOrEnqueue(track),
                          onLongPress:
                              isVideos ? null : () => _playNow(track),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 9),
                            decoration: BoxDecoration(
                              color: current ? const Color(0x331ED760) : null,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              children: [
                                TrackArtwork(
                                  url: track.artworkUrl,
                                  size: 52,
                                  radius: 9,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        track.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: AppColors.text,
                                          fontSize: 14,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              track.artist,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                color: AppColors.muted,
                                                fontSize: 11,
                                              ),
                                            ),
                                          ),
                                          if (badge != null) ...[
                                            const SizedBox(width: 6),
                                            Text(
                                              badge,
                                              style: const TextStyle(
                                                color: AppColors.green,
                                                fontSize: 9,
                                                fontWeight: FontWeight.w900,
                                                letterSpacing: 0.6,
                                              ),
                                            ),
                                          ],
                                          const SizedBox(width: 6),
                                          SourceChip(source: track.source),
                                          const SizedBox(width: 6),
                                          Text(
                                            track.formattedDuration,
                                            style: const TextStyle(
                                              color: AppColors.faint,
                                              fontSize: 10,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                if (isVideos)
                                  const Icon(Icons.play_circle_outline,
                                      color: AppColors.green, size: 28)
                                else
                                  IconButton(
                                    icon: Icon(
                                      current
                                          ? Icons.equalizer
                                          : Icons.play_arrow,
                                      color: AppColors.green,
                                    ),
                                    tooltip: 'Play now',
                                    onPressed: () => _playNow(track),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _emptyState(bool isVideos) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 92,
                height: 92,
                decoration: const BoxDecoration(
                  color: AppColors.surfaceLight,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  isVideos ? Icons.movie_outlined : Icons.music_note,
                  size: 44,
                  color: AppColors.faint,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                isVideos ? 'Watch on the left' : 'Listen on the right',
                style: const TextStyle(
                  color: AppColors.text,
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                isVideos
                    ? 'Search YouTube videos, then tap one to watch.'
                    : 'SoundCloud + song-only YouTube results. Tap to play or queue.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.faint, fontSize: 12),
              ),
            ],
          ),
        ),
      );
}
