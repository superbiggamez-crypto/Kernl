// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/track.dart';
import '../services/audio_player_service.dart';
import '../services/extractor_service.dart';
import 'app_theme.dart';
import 'widgets/artwork.dart';
import 'widgets/track_tile.dart';

/// Spotify-style artist page: channel hero, songs-only upload list and one-tap
/// playback. Artist data comes from Invidious, never from Spotify assets.
class ArtistScreen extends StatefulWidget {
  final String channelId;
  final String initialName;

  const ArtistScreen({
    super.key,
    required this.channelId,
    required this.initialName,
  });

  @override
  State<ArtistScreen> createState() => _ArtistScreenState();
}

class _ArtistScreenState extends State<ArtistScreen> {
  Map<String, dynamic>? _artist;
  List<Track> _tracks = <Track>[];
  bool _loading = true;
  String? _error;
  final _searchController = TextEditingController();
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final extractor = context.read<ExtractorService>();
    try {
      final results = await Future.wait(<Future<dynamic>>[
        extractor.fetchArtist(widget.channelId),
        extractor.fetchArtistTracks(widget.channelId),
      ]);
      if (!mounted) return;
      setState(() {
        _artist = results.first as Map<String, dynamic>;
        _tracks = results.last as List<Track>;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  Future<void> _playAll({bool shuffle = false}) async {
    if (_tracks.isEmpty) return;
    HapticFeedback.lightImpact();
    final tracks = List<Track>.from(_tracks);
    if (shuffle) tracks.shuffle();
    await context
        .read<AudioPlayerService>()
        .playNow(tracks.first, context: tracks);
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        backgroundColor: AppColors.background,
        body: Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null) {
      return Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(title: const Text('Artist')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline,
                    size: 42, color: AppColors.danger),
                const SizedBox(height: 14),
                Text(_error!,
                    style: AppFont.caption, textAlign: TextAlign.center),
                const SizedBox(height: 20),
                GreenButton(
                  label: 'Retry',
                  icon: Icons.refresh,
                  onPressed: _load,
                ),
              ],
            ),
          ),
        ),
      );
    }

    final artist = _artist!;
    final name = (artist['name'] ?? widget.initialName).toString();
    final avatar = (artist['avatarUrl'] ?? '').toString();
    final banner = (artist['bannerUrl'] ?? '').toString();
    final subscribers = artist['subscribers'] as int? ?? 0;
    final query = _searchQuery.trim().toLowerCase();
    final visibleTracks = query.isEmpty
        ? _tracks
        : _tracks.where((track) {
            return track.displayTitle.toLowerCase().contains(query) ||
                track.displayArtist.toLowerCase().contains(query);
          }).toList();

    return Scaffold(
      backgroundColor: AppColors.background,
      body: CustomScrollView(
        slivers: <Widget>[
          SliverAppBar(
            expandedHeight: 320,
            pinned: true,
            backgroundColor: AppColors.background,
            flexibleSpace: FlexibleSpaceBar(
              collapseMode: CollapseMode.pin,
              background: Stack(
                fit: StackFit.expand,
                children: [
                  if (banner.isNotEmpty)
                    Image.network(
                      banner,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const ColoredBox(
                        color: AppColors.highlight,
                      ),
                    )
                  else
                    const ColoredBox(color: AppColors.highlight),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color(0x33000000),
                          AppColors.background,
                        ],
                        stops: <double>[0, 1],
                      ),
                    ),
                  ),
                  Positioned(
                    left: 20,
                    bottom: 18,
                    right: 20,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        CachedArtwork(
                          url: avatar,
                          size: 104,
                          radius: 999,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: AppFont.heading,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                subscribers > 0
                                    ? '${_formatSubscribers(subscribers)} subscribers · ${_tracks.length} tracks'
                                    : '${_tracks.length} tracks',
                                style: AppFont.subtitle.copyWith(
                                  color: Colors.white.withValues(alpha: 0.82),
                                ),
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
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
              child: Row(
                children: [
                  FilledButton.icon(
                    onPressed:
                        _tracks.isEmpty ? null : () => unawaited(_playAll()),
                    icon: const Icon(Icons.play_arrow_rounded, size: 22),
                    label: const Text('Play'),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.green,
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 12,
                      ),
                      textStyle: AppFont.rowTitle,
                    ),
                  ),
                  const SizedBox(width: 10),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.text,
                      side: BorderSide(
                        color: Colors.white.withValues(alpha: 0.16),
                      ),
                      shape: const StadiumBorder(),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                    ),
                    onPressed: _tracks.isEmpty
                        ? null
                        : () => unawaited(_playAll(shuffle: true)),
                    icon: const Icon(Icons.shuffle_rounded, size: 18),
                    label: const Text('Shuffle'),
                  ),
                ],
              ),
            ),
          ),
          if (_tracks.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: TextField(
                  controller: _searchController,
                  onChanged: (value) => setState(() => _searchQuery = value),
                  style: AppFont.subtitle.copyWith(color: AppColors.text),
                  decoration: InputDecoration(
                    hintText: 'Find a track',
                    hintStyle: AppFont.subtitle.copyWith(
                      color: AppColors.tertiaryText,
                    ),
                    prefixIcon: const Icon(
                      Icons.search_rounded,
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
                  ),
                ),
              ),
            ),
          if (_tracks.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text('Tracks', style: AppFont.title),
                    ),
                    Text(
                      query.isEmpty
                          ? '${_tracks.length} tracks'
                          : '${visibleTracks.length} found',
                      style: AppFont.caption,
                    ),
                  ],
                ),
              ),
            ),
          if (visibleTracks.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyState(
                icon: Icons.music_off_outlined,
                title: _tracks.isEmpty ? 'No songs yet' : 'No matches',
                message: _tracks.isEmpty
                    ? 'This artist has no playable uploads right now.'
                    : 'Try a different title or artist name.',
              ),
            )
          else
            SliverList.builder(
              itemCount: visibleTracks.length,
              itemBuilder: (context, index) {
                final track = visibleTracks[index];
                final player = context.read<AudioPlayerService>();
                return TrackTile(
                  track: track,
                  isCurrent: player.isCurrent(track),
                  isQueued: player.isQueued(track),
                  onTap: () => unawaited(
                    player.playNow(track, context: _tracks),
                  ),
                  onPlayNow: () => unawaited(
                    player.playNow(track, context: _tracks),
                  ),
                  onPlayNext: () {
                    player.queueNext(track);
                    _toast('Added next');
                  },
                  onAddToQueue: () {
                    player.enqueue(track);
                    _toast('Added to queue');
                  },
                );
              },
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 110)),
        ],
      ),
    );
  }

  String _formatSubscribers(int count) {
    if (count >= 1000000) {
      return '${(count / 1000000).toStringAsFixed(1)}M';
    }
    if (count >= 1000) {
      return '${(count / 1000).toStringAsFixed(1)}K';
    }
    return count.toString();
  }
}
