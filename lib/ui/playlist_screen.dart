import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/playlist.dart';
import '../models/track.dart';
import '../services/audio_player_service.dart';
import '../services/import/import_service.dart';
import '../services/import/track_matcher.dart';
import '../services/playlist_storage.dart';
import 'app_theme.dart';
import 'widgets/artwork.dart';

class PlaylistScreen extends StatefulWidget {
  final String playlistId;
  final ImportService importService;
  final PlaylistStorage storage;

  const PlaylistScreen({
    super.key,
    required this.playlistId,
    required this.importService,
    required this.storage,
  });

  @override
  State<PlaylistScreen> createState() => _PlaylistScreenState();
}

class _PlaylistScreenState extends State<PlaylistScreen> {
  Playlist? _playlist;
  List<PlaylistTrack> _tracks = <PlaylistTrack>[];
  bool _loading = true;
  String? _error;
  final _filterController = TextEditingController();
  String _filterQuery = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _filterController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final playlist = widget.storage.playlistById(widget.playlistId);
      if (playlist == null) {
        setState(() {
          _loading = false;
          _error = 'Playlist not found.';
        });
        return;
      }
      final tracks = widget.storage.tracksForPlaylist(playlist.id);
      if (!mounted) return;
      setState(() {
        _playlist = playlist;
        _tracks = tracks;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _playAll() async {
    if (_playlist == null || _tracks.isEmpty) return;
    final player = context.read<AudioPlayerService>();
    final tracks = _tracks.map((pt) => pt.track).toList();
    await player.playNow(tracks.first, context: tracks);
  }

  Future<void> _shufflePlay() async {
    if (_playlist == null || _tracks.isEmpty) return;
    final player = context.read<AudioPlayerService>();
    final tracks = _tracks.map((pt) => pt.track).toList();
    tracks.shuffle();
    await player.playNow(tracks.first, context: tracks);
  }

  Future<void> _removeTrack(PlaylistTrack track) async {
    await widget.storage.removePlaylistTrack(widget.playlistId, track.position);
    await _load();
  }

  Future<void> _renamePlaylist() async {
    final controller = TextEditingController(text: _playlist?.name);
    final result = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Rename playlist'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'Playlist name',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('Rename'),
          ),
        ],
      ),
    );
    if (result == null || result.isEmpty) return;
    final updated = Playlist(
      id: _playlist!.id,
      name: result,
      coverUrl: _playlist!.coverUrl,
      sourceUrl: _playlist!.sourceUrl,
      source: _playlist!.source,
      owner: _playlist!.owner,
      createdAt: _playlist!.createdAt,
      updatedAt: DateTime.now(),
    );
    await widget.storage.savePlaylist(updated);
    await _load();
  }

  Future<void> _deletePlaylist() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Delete playlist?'),
        content: const Text(
          'This will remove the playlist but not the songs themselves.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await widget.storage.deletePlaylist(widget.playlistId);
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  Duration _totalDuration() {
    return _tracks.fold<Duration>(
      Duration.zero,
      (sum, pt) => sum + pt.track.duration,
    );
  }

  String _formatDuration(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(
        backgroundColor: AppColors.background,
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null) {
      return Scaffold(
        backgroundColor: AppColors.background,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline,
                  color: AppColors.danger, size: 48),
              const SizedBox(height: 16),
              Text(_error!, style: AppFont.caption),
              const SizedBox(height: 24),
              GreenButton(
                label: 'Retry',
                icon: Icons.refresh,
                onPressed: _load,
              ),
            ],
          ),
        ),
      );
    }
    final playlist = _playlist!;
    final totalDuration = _formatDuration(_totalDuration());

    final filter = _filterQuery.trim().toLowerCase();
    final visibleTracks = filter.isEmpty
        ? _tracks
        : _tracks.where((item) {
            return item.track.displayTitle.toLowerCase().contains(filter) ||
                item.track.displayArtist.toLowerCase().contains(filter);
          }).toList();

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: CustomScrollView(
          key: const PageStorageKey<String>('playlist_scroll'),
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: 'Back',
                      icon: const Icon(Icons.keyboard_arrow_down),
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    const Expanded(
                      child: Text('Your playlist', style: AppFont.heading),
                    ),
                    PopupMenuButton<String>(
                      color: AppColors.highlight,
                      onSelected: (value) async {
                        switch (value) {
                          case 'rename':
                            await _renamePlaylist();
                            break;
                          case 'resync':
                            await _reSync();
                            break;
                          case 'delete':
                            await _deletePlaylist();
                            break;
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'rename',
                          child: Text('Rename playlist'),
                        ),
                        PopupMenuItem(
                          value: 'resync',
                          child: Text('Re-sync from source'),
                        ),
                        PopupMenuItem(
                          value: 'delete',
                          child: Text('Delete playlist'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                child: _PlaylistHero(
                  playlist: playlist,
                  trackCount: _tracks.length,
                  duration: totalDuration,
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 14),
                child: Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _tracks.isEmpty
                            ? null
                            : () => unawaited(_playAll()),
                        icon: const Icon(Icons.play_arrow_rounded, size: 22),
                        label: const Text('Play all'),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.green,
                          foregroundColor: Colors.black,
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          textStyle: AppFont.rowTitle,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton.icon(
                      onPressed: _tracks.isEmpty
                          ? null
                          : () => unawaited(_shufflePlay()),
                      icon: const Icon(Icons.shuffle_rounded, size: 18),
                      label: const Text('Shuffle'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.text,
                        side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.16),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 13,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                child: TextField(
                  controller: _filterController,
                  onChanged: (value) => setState(() => _filterQuery = value),
                  style: AppFont.subtitle.copyWith(color: AppColors.text),
                  decoration: InputDecoration(
                    hintText: 'Find in this playlist',
                    hintStyle: AppFont.subtitle.copyWith(
                      color: AppColors.tertiaryText,
                    ),
                    prefixIcon: const Icon(
                      Icons.search_rounded,
                      color: AppColors.secondaryText,
                    ),
                    suffixIcon: _filterQuery.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear filter',
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () {
                              _filterController.clear();
                              setState(() => _filterQuery = '');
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
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text('Tracks', style: AppFont.title),
                    ),
                    Text(
                      filter.isEmpty
                          ? '${_tracks.length} total'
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
                  icon: _tracks.isEmpty
                      ? Icons.queue_music_rounded
                      : Icons.search_off_rounded,
                  title:
                      _tracks.isEmpty ? 'This playlist is empty' : 'No matches',
                  message: _tracks.isEmpty
                      ? 'Tracks from the source will appear here after import.'
                      : 'Try a different title or artist.',
                ),
              )
            else
              SliverList.builder(
                itemCount: visibleTracks.length,
                itemBuilder: (context, index) =>
                    _trackRow(visibleTracks[index]),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 110)),
          ],
        ),
      ),
    );
  }

  Widget _trackRow(PlaylistTrack pt) {
    final player = context.read<AudioPlayerService>();
    final isCurrent = player.isCurrent(pt.track);
    final isQueued = player.isQueued(pt.track);

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(vertical: 4),
      leading: SizedBox(
        width: 40,
        child: Text(
          '${pt.position + 1}',
          style: AppFont.caption.copyWith(
            color: AppColors.secondaryText,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      title: Text(
        pt.track.displayTitle,
        style: AppFont.rowTitle.copyWith(
          fontWeight: FontWeight.w600,
          color: isCurrent ? AppColors.green : AppColors.text,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        pt.track.displayArtist,
        style: AppFont.caption,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (pt.matchScore != null)
            Text(
              '${pt.matchScore!.toInt()}%',
              style: AppFont.caption.copyWith(
                color: AppColors.secondaryText,
                fontSize: 10,
              ),
            ),
          const SizedBox(width: 8),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert, color: AppColors.secondaryText),
            onSelected: (value) async {
              switch (value) {
                case 'play':
                  await _playTrack(pt.track);
                  break;
                case 'next':
                  player.queueNext(pt.track);
                  break;
                case 'queue':
                  player.enqueue(pt.track);
                  break;
                case 'remove':
                  await _removeTrack(pt);
                  break;
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(value: 'play', child: Text('Play')),
              PopupMenuItem(value: 'next', child: Text('Play next')),
              PopupMenuItem(value: 'queue', child: Text('Add to queue')),
              PopupMenuItem(value: 'remove', child: Text('Remove')),
            ],
          ),
        ],
      ),
      onTap: () => _playTrack(pt.track),
    );
  }

  Future<void> _playTrack(Track track) async {
    final player = context.read<AudioPlayerService>();
    final tracks = _tracks.map((pt) => pt.track).toList();
    await player.playNow(track, context: tracks);
  }

  Future<void> _reSync() async {
    final sourceUrl = _playlist?.sourceUrl;
    if (sourceUrl == null || sourceUrl.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('This playlist has no source to re-sync.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final url = Uri.parse(sourceUrl);
      final imported = await widget.importService.fetchPlaylist(url);
      final matches = await widget.importService.matchTracks(imported.tracks);
      final updatedTracks = <PlaylistTrack>[];
      for (var i = 0; i < matches.length; i++) {
        final m = matches[i];
        if (m.match == null) continue;
        final existing = _tracks.firstWhere(
          (pt) =>
              pt.track.id == m.match!.id && pt.track.source == m.match!.source,
          orElse: () => PlaylistTrack(
            playlistId: widget.playlistId,
            position: i,
            track: m.match!,
            matchScore: m.score,
            originalTitle: m.source.title,
            originalArtist: m.source.primaryArtist,
          ),
        );
        updatedTracks.add(existing.copyWith(position: i));
      }
      await widget.storage.savePlaylistTracks(widget.playlistId, updatedTracks);
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Re-sync failed: $e';
      });
    }
  }
}

class _PlaylistHero extends StatelessWidget {
  const _PlaylistHero({
    required this.playlist,
    required this.trackCount,
    required this.duration,
  });

  final Playlist playlist;
  final int trackCount;
  final String duration;

  @override
  Widget build(BuildContext context) {
    final cover = playlist.coverUrl;
    return Container(
      height: 224,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF254835), Color(0xFF19221D), AppColors.surface],
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.3),
                  blurRadius: 18,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: cover != null && cover.isNotEmpty
                ? CachedArtwork(url: cover, size: 144, radius: 14)
                : Container(
                    width: 144,
                    height: 144,
                    decoration: BoxDecoration(
                      color: AppColors.highlight,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(
                      Icons.queue_music_rounded,
                      color: AppColors.secondaryText,
                      size: 54,
                    ),
                  ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Text(
                    playlist.source.toUpperCase(),
                    style: AppFont.eyebrow.copyWith(color: AppColors.green),
                  ),
                  const SizedBox(height: 7),
                  Text(
                    playlist.name,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: AppFont.heading.copyWith(
                      fontSize: 20,
                      height: 1.1,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (playlist.owner != null)
                    Text(
                      'By ${playlist.owner}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppFont.caption.copyWith(
                        color: AppColors.secondaryText,
                      ),
                    ),
                  const SizedBox(height: 5),
                  Text(
                    '$trackCount songs · $duration',
                    style: AppFont.caption.copyWith(
                      color: AppColors.secondaryText,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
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
