// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../../models/track.dart';
import '../../services/audio_player_service.dart';
import '../../services/extractor_service.dart';
import '../../services/history_manager.dart';
import '../../services/reco/queue_curator.dart';
import '../app_theme.dart';
import 'shelf.dart';

/// Home shelves produced by the Section I curator. Loading is deferred until
/// after the first frame and failures simply leave a shelf out.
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
  static const _shelves = <(String, Color)>[
    ('Made for you', Color(0xFF1DB954)),
    ('Radio', Color(0xFF8D67AB)),
    ('Discover Weekly', Color(0xFFE8115B)),
    ('Smart shuffle', Color(0xFF27856A)),
  ];

  final Map<String, List<Track>> _tracks = {};
  final Map<String, String> _reasons = {};

  @override
  void initState() {
    super.initState();
    widget.history.addListener(_reload);
    WidgetsBinding.instance.addPostFrameCallback((_) => _reload());
  }

  @override
  void dispose() {
    widget.history.removeListener(_reload);
    super.dispose();
  }

  void _reload() {
    unawaited(_load());
  }

  Future<void> _load() async {
    final entries = widget.history.entries.take(30).toList();
    final recent = entries
        .map(
          (e) => Track(
            id: e.id,
            source: e.source,
            title: e.title,
            artist: e.artist,
            artworkUrl: e.artworkUrl,
            duration: Duration(seconds: e.durationSeconds),
          ),
        )
        .toList();
    final seed = widget.player.currentTrack ?? (recent.isEmpty ? null : recent.first);
    if (seed == null || !mounted) return;

    final curator = RuleBasedCurator(widget.extractor);
    final now = DateTime.now();
    final random = Random(now.day);
    final shuffled = List<Track>.from(recent)..shuffle(random);

    for (var i = 0; i < _shelves.length; i++) {
      final title = _shelves[i].$1;
      final historyForShelf = i == 3 && shuffled.isNotEmpty ? shuffled : recent;
      final context = CurationContext(
        currentTrack: seed,
        queue: widget.player.queue,
        recentHistory: historyForShelf.take(10).toList(),
        now: now,
        timeOfDay: now.hour,
        weekday: now.weekday - 1,
      );
      try {
        final segment = await curator.nextSegment(context).timeout(
              const Duration(seconds: 8),
            );
        if (!mounted || segment == null || segment.tracks.isEmpty) continue;
        setState(() {
          _tracks[title] = segment.tracks.take(8).toList();
          for (final track in segment.tracks) {
            final reason = segment.reasons[track.id] ?? segment.introText;
            if (reason != null && reason.isNotEmpty) {
              _reasons[track.id] = reason;
            }
          }
        });
      } catch (_) {
        // A shelf is optional; leave it out instead of blocking the page.
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final entry in _shelves)
          if (_tracks[entry.$1]?.isNotEmpty ?? false)
            Shelf(
              title: entry.$1,
              cards: _tracks[entry.$1]!
                  .map(
                    (track) => ShelfCard(
                      artworkUrl: track.artworkUrl,
                      title: track.displayTitle,
                      subtitle: _reasons[track.id] ?? track.displayArtist,
                      accent: entry.$2,
                      onTap: () => unawaited(
                        widget.onPlay(track, _tracks[entry.$1]!),
                      ),
                    ),
                  )
                  .toList(),
            ),
      ],
    );
  }
}
