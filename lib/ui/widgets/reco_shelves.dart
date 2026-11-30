// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/track.dart';
import '../../services/audio_player_service.dart';
import '../../services/extractor_service.dart';
import '../../services/history_manager.dart';
import '../../services/reco/queue_curator.dart';
import '../app_theme.dart';
import 'shelf.dart';

class RecoShelves extends StatefulWidget {
  const RecoShelves({
    super.key,
    required this.player,
    required this.extractor,
    required this.history,
    required this.onPlay,
  });

  final AudioPlayerService player;
  final ExtractorService extractor;
  final HistoryManager history;
  final Future<void> Function(Track track, List<Track> context) onPlay;

  @override
  State<RecoShelves> createState() => _RecoShelvesState();
}

class _RecoShelvesState extends State<RecoShelves> {
  List<Track> _recommendations = <Track>[];
  List<YouTubePlaylistRecommendation> _playlists =
      <YouTubePlaylistRecommendation>[];
  Map<String, String> _reasons = <String, String>{};
  String? _observedTrackKey;
  int _generation = 0;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _observedTrackKey = _trackKey(widget.player.currentTrack);
    widget.history.addListener(_reload);
    widget.player.addListener(_onPlayerChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _reload());
  }

  @override
  void dispose() {
    _generation++;
    widget.history.removeListener(_reload);
    widget.player.removeListener(_onPlayerChanged);
    super.dispose();
  }

  static String? _trackKey(Track? track) =>
      track == null ? null : '${track.source}|${track.id}';

  void _onPlayerChanged() {
    final key = _trackKey(widget.player.currentTrack);
    if (key == _observedTrackKey) return;
    _observedTrackKey = key;
    _reload();
  }

  void _reload() {
    unawaited(_load());
  }

  Future<void> _load() async {
    final entries = widget.history.entries.take(30).toList();
    final recent = entries
        .map(
          (entry) => Track(
            id: entry.id,
            source: entry.source,
            title: entry.title,
            artist: entry.artist,
            artworkUrl: entry.artworkUrl,
            duration: Duration(seconds: entry.durationSeconds),
          ),
        )
        .toList();
    final seed =
        widget.player.currentTrack ?? (recent.isEmpty ? null : recent.first);
    if (seed == null || !mounted) return;

    final generation = ++_generation;
    setState(() {
      _loading = true;
      _recommendations = <Track>[];
      _playlists = <YouTubePlaylistRecommendation>[];
      _reasons = <String, String>{};
    });

    final now = DateTime.now();
    final context = CurationContext(
      currentTrack: seed,
      queue: widget.player.queue,
      recentHistory: recent.take(10).toList(),
      now: now,
      timeOfDay: now.hour,
      weekday: now.weekday - 1,
    );
    final curator = RuleBasedCurator(widget.extractor);
    final recommendationsFuture = curator
        .nextSegment(context)
        .timeout(const Duration(seconds: 8))
        .catchError((Object _) => null);
    final playlistsFuture = widget.extractor
        .searchYouTubePlaylists(
          '${seed.displayTitle} ${seed.displayArtist} playlist',
          limit: 6,
        )
        .timeout(const Duration(seconds: 8))
        .catchError((Object _) => <YouTubePlaylistRecommendation>[]);

    final results = await Future.wait<Object?>([
      recommendationsFuture,
      playlistsFuture,
    ]);
    if (!mounted || generation != _generation) return;

    final segment = results[0] as CuratedSegment?;
    final playlists = results[1] as List<YouTubePlaylistRecommendation>;
    setState(() {
      _recommendations = segment?.tracks ?? <Track>[];
      _playlists = playlists;
      _reasons = <String, String>{
        if (segment != null)
          for (final track in segment.tracks)
            if (segment.reasons[track.id] != null)
              track.id: segment.reasons[track.id]!,
      };
      _loading = false;
    });
  }

  Future<void> _playPlaylist(
    YouTubePlaylistRecommendation playlist,
  ) async {
    try {
      final items = await widget.extractor
          .resolveYouTubePlaylist(playlist.id)
          .timeout(const Duration(seconds: 12));
      final tracks = items
          .map((item) {
            final id = (item['videoId'] ?? '').toString();
            if (id.isEmpty) return null;
            final durationSeconds =
                (item['durationSeconds'] as num?)?.toInt() ?? 0;
            return Track(
              id: id,
              source: 'youtube',
              title: (item['title'] ?? 'Untitled').toString(),
              artist: (item['author'] ?? 'Unknown artist').toString(),
              artworkUrl: 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
              duration: Duration(seconds: durationSeconds),
            );
          })
          .whereType<Track>()
          .where(widget.extractor.isSongTrack)
          .toList();
      if (tracks.isEmpty) {
        _showMessage('That playlist has no playable songs right now.');
        return;
      }
      await widget.onPlay(tracks.first, tracks);
    } catch (_) {
      _showMessage('Could not load that community playlist.');
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final recommendationCards = _recommendations
        .map(
          (track) => ShelfCard(
            artworkUrl: track.artworkUrl,
            title: track.displayTitle,
            subtitle: _reasons[track.id] ?? track.displayArtist,
            accent: const Color(0xFF1DB954),
            onTap: () => unawaited(
              widget.onPlay(track, _recommendations),
            ),
          ),
        )
        .toList();
    final playlistCards = _playlists
        .map(
          (playlist) => ShelfCard(
            artworkUrl: playlist.thumbnailUrl,
            title: playlist.title,
            subtitle: playlist.videoCount > 0
                ? '${playlist.author} · ${playlist.videoCount} songs'
                : playlist.author,
            accent: const Color(0xFF8D67AB),
            onTap: () => unawaited(_playPlaylist(playlist)),
          ),
        )
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (recommendationCards.isNotEmpty)
          Shelf(
            title: 'Similar songs, different tracks',
            cards: recommendationCards,
          ),
        if (playlistCards.isNotEmpty)
          Shelf(
            title: 'Community playlists',
            cards: playlistCards,
          ),
        if (_loading && recommendationCards.isEmpty && playlistCards.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 22),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          ),
      ],
    );
  }
}
