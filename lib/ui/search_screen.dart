import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/track.dart';
import '../services/audio_player_service.dart';
import '../services/extractor_service.dart';

/// Search screen: TextField (debounced 300ms) → parallel YouTube Music +
/// SoundCloud search → real results → tap to play immediately at front.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _controller = TextEditingController();
  Timer? _debounce;

  List<Track> _results = [];
  bool _isSearching = false;
  String? _error;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onSearchChanged(String query) {
    _debounce?.cancel();
    setState(() {
      _error = null;
      if (query.trim().isEmpty) {
        _results = [];
        _isSearching = false;
      }
    });
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (query.trim().isNotEmpty) {
        _search(query);
      }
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
        _results = results; // REAL results only — never mock
        _isSearching = false;
        if (results.isEmpty) _error = 'No results found';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSearching = false;
        _error = 'Failed to search — check connection';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Search error: $e'), backgroundColor: Colors.red),
      );
    }
  }

  Future<void> _playNow(Track track) async {
    final player = context.read<AudioPlayerService>();
    try {
      await player.playNow(track, context: _results);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Playing "${track.title}"')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Playback failed: $e'), backgroundColor: Colors.red),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Search'), backgroundColor: Colors.black),
      backgroundColor: Colors.black,
      body: Column(
        children: [
          // Search bar
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              controller: _controller,
              style: const TextStyle(color: Colors.white),
              decoration: InputDecoration(
                hintText: 'Search YouTube Music + SoundCloud',
                hintStyle: const TextStyle(color: Colors.grey),
                filled: true,
                fillColor: const Color(0xFF1A1A1A),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none,
                ),
                prefixIcon: const Icon(Icons.search, color: Colors.grey),
                suffixIcon: _controller.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, color: Colors.grey),
                        onPressed: () {
                          _controller.clear();
                          _onSearchChanged('');
                        },
                      )
                    : null,
              ),
              onChanged: _onSearchChanged,
              onSubmitted: (v) {
                _debounce?.cancel();
                if (v.trim().isNotEmpty) _search(v);
              },
            ),
          ),

          if (_isSearching)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation(Colors.white),
                    ),
                  ),
                  SizedBox(width: 10),
                  Text('Searching...', style: TextStyle(color: Colors.grey)),
                ],
              ),
            ),

          if (_error != null && !_isSearching)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                _error!,
                style: const TextStyle(color: Colors.grey),
                textAlign: TextAlign.center,
              ),
            ),

          // Results list — REAL results only
          Expanded(
            child: _results.isEmpty
                ? const Center(
                    child: Text(
                      'Search for a song',
                      style: TextStyle(color: Colors.grey),
                    ),
                  )
                : ListView.builder(
                    itemCount: _results.length,
                    itemBuilder: (context, index) {
                      final track = _results[index];
                      return ListTile(
                        leading: track.artworkUrl != null
                            ? Image.network(track.artworkUrl!,
                                width: 52, height: 52, fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) =>
                                    const Icon(Icons.music_note, color: Colors.grey))
                            : const Icon(Icons.music_note, color: Colors.grey),
                        title: Text(track.title,
                            style: const TextStyle(color: Colors.white),
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          '${track.artist} • ${track.source.toUpperCase()}',
                          style: const TextStyle(color: Colors.grey),
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Text(track.formattedDuration,
                            style: const TextStyle(color: Colors.grey)),
                        onTap: () => _playNow(track),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
