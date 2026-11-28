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
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;

  /// 0 = VIDEOS (left), 1 = SONGS (right).
  int _tab = 1;

  List<Track> _videos = [];
  List<Track> _songs = [];
  bool _isSearching = false;
  String? _error;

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
    setState(() {
      _isSearching = true;
      _error = null;
    });

    final extractor = context.read<ExtractorService>();
    try {
      final results = await extractor.searchAll(query);
      if (!mounted) return;
      setState(() {
        _videos =
            results.where((track) => track.source == 'youtube').toList();
        _songs = results.where(extractor.isSongTrack).toList();
        _isSearching = false;
        if (_videos.isEmpty && _songs.isEmpty) {
          _error = 'No results found';
        }
      });
    } catch (e) {
      if (!mounted) return;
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

  /// Normal tap: start playback only when idle; otherwise add to UP NEXT.
  Future<void> _playOrEnqueue(Track track) async {
    final player = context.read<AudioPlayerService>();
    if (player.currentTrack == null) {
      await _playNow(track);
      return;
    }
    player.enqueue(track);
    _toast('Queued ${track.title}', green: true);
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
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: green ? AppColors.greenDark : AppColors.danger,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  Widget _sideButton({
    required int index,
    required IconData icon,
    required String label,
    required int count,
  }) {
    final active = _tab == index;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => setState(() => _tab = index),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: active ? AppColors.green : AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 16,
                color: active ? Colors.black : AppColors.muted,
              ),
              const SizedBox(width: 7),
              Text(
                label,
                style: TextStyle(
                  color: active ? Colors.black : AppColors.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.7,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '$count',
                style: TextStyle(
                  color: active ? Colors.black54 : AppColors.faint,
                  fontSize: 11,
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
    final isVideos = _tab == 0;
    final list = isVideos ? _videos : _songs;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Search'),
        actions: [
          IconButton(
            icon: const Icon(Icons.history),
            tooltip: 'Clear search',
            onPressed: () {
              _controller.clear();
              _focus.unfocus();
              _onSearchChanged('');
            },
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              controller: _controller,
              focusNode: _focus,
              style: const TextStyle(color: AppColors.text, fontSize: 15),
              decoration: InputDecoration(
                hintText: 'Search videos or songs…',
                hintStyle: const TextStyle(color: AppColors.faint),
                prefixIcon: const Icon(Icons.search, color: AppColors.muted),
                suffixIcon: _controller.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.close, color: AppColors.muted),
                        onPressed: () {
                          _controller.clear();
                          _onSearchChanged('');
                        },
                      )
                    : null,
                filled: true,
                fillColor: AppColors.surfaceLight,
                contentPadding: const EdgeInsets.symmetric(vertical: 14),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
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
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Row(
              children: [
                _sideButton(
                  index: 0,
                  icon: Icons.play_circle_fill,
                  label: 'VIDEOS',
                  count: _videos.length,
                ),
                const SizedBox(width: 8),
                _sideButton(
                  index: 1,
                  icon: Icons.audiotrack,
                  label: 'SONGS',
                  count: _songs.length,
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
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0x22F44336),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _error!,
                  style: const TextStyle(
                      color: Color(0xFFFFCDD2), fontSize: 12),
                ),
              ),
            ),

          Expanded(
            child: list.isEmpty
                ? _emptyState(isVideos)
                : ListView.separated(
                    padding: const EdgeInsets.only(bottom: 16),
                    itemCount: list.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 4),
                    itemBuilder: (context, index) {
                      final track = list[index];
                      return Card(
                        color: AppColors.surface,
                        margin:
                            const EdgeInsets.symmetric(horizontal: 10),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => isVideos
                              ? _watch(track)
                              : _playOrEnqueue(track),
                          onLongPress: isVideos ? null : () => _playNow(track),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 8),
                            child: Row(
                              children: [
                                TrackArtwork(
                                  url: track.artworkUrl,
                                  size: 50,
                                  radius: 8,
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
                                                fontSize: 12,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          SourceChip(source: track.source),
                                          const SizedBox(width: 6),
                                          Text(
                                            track.formattedDuration,
                                            style: const TextStyle(
                                              color: AppColors.faint,
                                              fontSize: 11,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Icon(
                                  isVideos
                                      ? Icons.play_circle_outline
                                      : Icons.play_arrow,
                                  color: AppColors.green,
                                  size: 28,
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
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
                width: 90,
                height: 90,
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
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                isVideos
                    ? 'Search YouTube videos, then tap one to watch it.'
                    : 'SoundCloud + song-only YouTube results. No videos here.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.faint, fontSize: 12),
              ),
            ],
          ),
        ),
      );
}
