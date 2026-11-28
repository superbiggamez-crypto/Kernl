import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/track.dart';
import '../services/audio_player_service.dart';
import '../services/history_manager.dart';

/// Queue screen — real queue data bound to AudioPlayerService.
///
/// - User-added songs come first; Smart DJ suggestions show "✨".
/// - Tap to play a track.
/// - Swipe to delete (notes recommended skips so Smart DJ adapts).
/// - Drag to reorder.
class QueueScreen extends StatefulWidget {
  const QueueScreen({super.key});

  @override
  State<QueueScreen> createState() => _QueueScreenState();
}

class _QueueScreenState extends State<QueueScreen> {
  late final AudioPlayerService _player;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _player = context.read<AudioPlayerService>();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Queue'), backgroundColor: Colors.black),
      backgroundColor: Colors.black,
      body: Consumer<AudioPlayerService>(
        builder: (context, player, child) {
          final queue = player.queue;
          if (queue.isEmpty) {
            return const Center(
              child: Text('Queue is empty',
                  style: TextStyle(color: Colors.grey)),
            );
          }
          return ReorderableListView.builder(
            itemCount: queue.length,
            buildDefaultDragHandles: false,
            onReorder: (oldIndex, newIndex) {
              final list = List<Track>.from(queue);
              final item = list.removeAt(oldIndex);
              list.insert(newIndex > oldIndex ? newIndex - 1 : newIndex, item);
              player.setQueue(list);
            },
            itemBuilder: (context, index) {
              final track = queue[index];
              return ListTile(
                key: ValueKey('${track.source}|${track.id}'),
                leading: track.artworkUrl != null
                    ? Image.network(track.artworkUrl!,
                        width: 44, height: 44, fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) =>
                            const Icon(Icons.music_note, color: Colors.grey))
                    : const Icon(Icons.music_note, color: Colors.grey),
                title: Row(
                  children: [
                    Expanded(
                      child: Text(track.title,
                          style: const TextStyle(color: Colors.white),
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                    if (track.isSuggested)
                      const Text('✨', style: TextStyle(color: Colors.blueAccent)),
                  ],
                ),
                subtitle: Text(
                  '${track.artist} • ${track.source.toUpperCase()}',
                  style: const TextStyle(color: Colors.grey),
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(track.formattedDuration,
                        style: const TextStyle(color: Colors.grey)),
                    const SizedBox(width: 8),
                    IconButton(
                      icon: const Icon(Icons.delete, color: Colors.redAccent),
                      onPressed: () => _remove(track),
                    ),
                  ],
                ),
                onTap: () => _play(track),
              );
            },
          );
        },
      ),
      bottomNavigationBar: _player.currentTrack != null
          ? ListTile(
              leading: const Icon(Icons.play_circle, color: Colors.blueAccent),
              title: Text(_player.currentTrack!.title,
                  style: const TextStyle(color: Colors.white),
                  maxLines: 1),
              subtitle: Text(_player.currentTrack!.artist,
                  style: const TextStyle(color: Colors.grey)),
              trailing: IconButton(
                icon: Icon(_player.isPlaying
                    ? Icons.pause
                    : Icons.play_arrow,
                    color: Colors.blueAccent),
                onPressed: _togglePlayPause,
              ),
            )
          : null,
    );
  }

  Future<void> _play(Track track) async {
    try {
      await _player.playNow(track, context: _player.queue);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Playback failed: $e'), backgroundColor: Colors.red),
      );
    }
  }

  Future<void> _togglePlayPause() async {
    try {
      await _player.togglePlayPause();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Playback failed: $e'), backgroundColor: Colors.red),
      );
    }
  }

  Future<void> _remove(Track track) async {
    // Smart DJ: if a recommended track is removed, note it as skipped so we
    // don't suggest similar tracks next time.
    if (track.isSuggested) {
      await context.read<HistoryManager>().recordPlay(
            trackId: track.id,
            title: track.title,
            artist: track.artist,
            source: track.source,
            listenPercent: 0.0,
            completedPlay: false,
          );
    }
    _player.removeFromQueue(track);
  }
}
