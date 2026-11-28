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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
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

  Future<void> _removeTrack(int index) async {
    final track = _tracks[index];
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
              const Icon(Icons.error_outline, color: AppColors.danger, size: 48),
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
                    child: Text('Playlist', style: AppFont.heading),
                  ),
                  PopupMenuButton<String>(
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
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'rename',
                        child: Text('Rename'),
                      ),
                      PopupMenuItem(
                        value: 'resync',
                        child: Text('Re-sync from source'),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Text('Delete'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (playlist.coverUrl != null && playlist.coverUrl!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      child: CachedArtwork(
                        url: playlist.coverUrl!,
                        size: 200,
                        radius: 12,
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          playlist.name,
                          style: AppFont.heading.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            if (playlist.owner != null)
                              Text(
                                'By ${playlist.owner}',
                                style: AppFont.caption,
                              ),
                            if (playlist.owner != null)
                              const SizedBox(width: 8),
                            Text(
                              '• ${_tracks.length} songs',
                              style: AppFont.caption,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '• $totalDuration',
                              style: AppFont.caption,
                            ),
                          ],
                        ),
                        const SizedBox(height: 20),
                        Row(
                          children: [
                            Expanded(
                              child: GreenButton(
                                label: 'Play all',
                                icon: Icons.play_arrow,
                                onPressed: _playAll,
                              ),
                            ),
                            const SizedBox(width: 12),
                            SizedBox(
                              width: 110,
                              child: GreenButton(
                                label: 'Shuffle',
                                icon: Icons.shuffle,
                                onPressed: _shufflePlay,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 20),
                        const Text(
                          'Tracks',
                          style: AppFont.eyebrow,
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: _tracks.length,
                      itemBuilder: (context, index) {
                        final pt = _tracks[index];
                        return _trackRow(index, pt);
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _trackRow(int index, PlaylistTrack pt) {
    final player = context.read<AudioPlayerService>();
    final isCurrent = player.isCurrent(pt.track);
    final isQueued = player.isQueued(pt.track);

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(vertical: 4),
      leading: SizedBox(
        width: 40,
        child: Text(
          '${index + 1}',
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
                  await _playTrack(index);
                  break;
                case 'next':
                  await player.playQueueItemAt(index);
                  break;
                case 'queue':
                  player.enqueue(pt.track);
                  break;
                case 'remove':
                  await _removeTrack(index);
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
      onTap: () => _playTrack(index),
    );
  }

  Future<void> _playTrack(int index) async {
    final player = context.read<AudioPlayerService>();
    final tracks = _tracks.map((pt) => pt.track).toList();
    await player.playNow(tracks[index], context: tracks);
  }

  Future<void> _reSync() async {
    setState(() => _loading = true);
    try {
      if (_playlist == null || _playlist!.sourceUrl == null) return;
      final url = Uri.parse(_playlist!.sourceUrl!);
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
      setState(() => _error = 'Re-sync failed: $e');
    }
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
