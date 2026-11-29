// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/history_entry.dart';
import '../models/track.dart';
import '../services/audio_player_service.dart';
import '../services/extractor_service.dart';
import '../services/features/features.dart';
import '../services/history_manager.dart';
import 'app_theme.dart';
import 'widgets/artwork.dart';
import 'widgets/dj_orb.dart';
import 'widgets/kernl_logo.dart';
import 'widgets/reco_shelves.dart';
import 'widgets/shelf.dart';

class HomeScreen extends StatefulWidget {
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenSearch;
  final ValueChanged<String> onQuickSearch;

  const HomeScreen({
    super.key,
    required this.onOpenSettings,
    required this.onOpenSearch,
    required this.onQuickSearch,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _history = HistoryManager.instance;
  List<PlayHistoryEntry> _recent = <PlayHistoryEntry>[];
  bool _loaded = false;

  static const _categories = <(String, IconData, Color, String)>[
    ('Music', Icons.music_note, Color(0xFF1DB954), 'music'),
    ('Podcasts', Icons.mic_none, Color(0xFF8D67AB), 'podcast'),
    ('Live', Icons.radio, Color(0xFFE8115B), 'live'),
    ('Chill', Icons.spa_outlined, Color(0xFF27856A), 'lofi chill'),
    ('Remix', Icons.graphic_eq, Color(0xFFBA5D07), 'remix'),
    ('SoundCloud', Icons.cloud_outlined, Color(0xFFFF7700), 'soundcloud'),
  ];

  @override
  void initState() {
    super.initState();
    _history.addListener(_refreshHistory);
    // History is local and non-essential: load it after the first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadHistory());
  }

  @override
  void dispose() {
    _history.removeListener(_refreshHistory);
    super.dispose();
  }

  void _refreshHistory() {
    if (!mounted || !_history.isLoaded) return;
    setState(() {
      _recent = _history.entries.take(24).toList();
      _loaded = true;
    });
  }

  Future<void> _loadHistory() async {
    final entries = await _history.getHistory();
    if (!mounted) return;
    setState(() {
      _recent = entries.take(24).toList();
      _loaded = true;
    });
    unawaited(
      KernlFeatures.instance.spotlight.indexTracks(
        _recent.take(12).map(_track),
      ),
    );
  }

  String get _greeting {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'Good morning';
    if (hour < 18) return 'Good afternoon';
    return 'Good evening';
  }

  static Track _track(PlayHistoryEntry entry) => Track(
        id: entry.id,
        source: entry.source,
        title: entry.title,
        artist: entry.artist,
        artworkUrl: entry.artworkUrl,
        duration: Duration(seconds: entry.durationSeconds),
      );

  Future<void> _play(PlayHistoryEntry entry) async {
    await _playTrack(_track(entry), _recent.map(_track).toList());
  }

  Future<void> _playTrack(Track track, List<Track> contextTracks) async {
    HapticFeedback.lightImpact();
    final player = context.read<AudioPlayerService>();
    try {
      await player.playNow(track, context: contextTracks);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not play that song right now.'),
          backgroundColor: AppColors.danger,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final top = _recent.take(8).map(_track).toList();
    final jump = _recent.skip(4).take(8).map(_track).toList();

    return Scaffold(
      backgroundColor: AppColors.background,
      body: Stack(
        children: [
          const Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 260,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFF1A3D2A), AppColors.background],
                  stops: [0, 1],
                ),
              ),
            ),
          ),
          SafeArea(
            child: CustomScrollView(
              key: const PageStorageKey<String>('home_scroll'),
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 10, 0),
                    child: Row(
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              KernlLogo(size: 24, rounded: false),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(_greeting, style: AppFont.heading),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Settings',
                          icon: const Icon(Icons.settings_outlined),
                          onPressed: widget.onOpenSettings,
                        ),
                      ],
                    ),
                  ),
                ),
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(16, 10, 16, 0),
                    child: DjOrb(),
                  ),
                ),
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(16, 4, 16, 2),
                    child: Text(
                      'What do you want to hear?',
                      style: AppFont.subtitle,
                    ),
                  ),
                ),

                // 2-column compact recent grid.
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                    child: !_loaded || _recent.isEmpty
                        ? EmptyState(
                            logo: KernlLogo(size: 80, rounded: false),
                            title: 'Your history starts here',
                            message:
                                'Play a song and it will appear instantly.',
                            action: GreenButton(
                              label: 'Find music',
                              icon: Icons.search,
                              compact: true,
                              onPressed: widget.onOpenSearch,
                            ),
                          )
                        : GridView.builder(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            itemCount: _recent.take(6).length,
                            gridDelegate:
                                const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 2,
                              mainAxisSpacing: 8,
                              crossAxisSpacing: 8,
                              childAspectRatio: 3.1,
                            ),
                            itemBuilder: (context, index) {
                              final entry = _recent[index];
                              return PressableCard(
                                color: AppColors.highlight,
                                padding: const EdgeInsets.only(right: 6),
                                onTap: () => unawaited(_play(entry)),
                                child: Row(
                                  children: [
                                    CachedArtwork(
                                      url: entry.artworkUrl,
                                      size: 44,
                                      radius: AppRadius.small - 1,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        entry.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: AppFont.rowTitle,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                  ),
                ),

                SliverToBoxAdapter(
                  child: Shelf(
                    title: 'Recently played',
                    cards: top
                        .map(
                          (track) => ShelfCard(
                            artworkUrl: track.artworkUrl,
                            title: track.displayTitle,
                            subtitle: track.displayArtist,
                            accent: const Color(0xFF1DB954),
                            onTap: () => unawaited(
                              _play(_recent.firstWhere(
                                (e) =>
                                    e.id == track.id &&
                                    e.source == track.source,
                              )),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),

                SliverToBoxAdapter(
                  child: Shelf(
                    title: 'Jump back in',
                    cards: jump
                        .map(
                          (track) => ShelfCard(
                            artworkUrl: track.artworkUrl,
                            title: track.displayTitle,
                            subtitle: track.displayArtist,
                            accent: const Color(0xFF8D67AB),
                            onTap: () => unawaited(
                              _play(_recent.firstWhere(
                                (e) =>
                                    e.id == track.id &&
                                    e.source == track.source,
                              )),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),

                SliverToBoxAdapter(
                  child: RecoShelves(
                    player: context.read<AudioPlayerService>(),
                    extractor: context.read<ExtractorService>(),
                    history: _history,
                    onPlay: _playTrack,
                  ),
                ),

                const SliverToBoxAdapter(
                  child: SectionTitle(title: 'Browse all'),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 110),
                  sliver: SliverGrid(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final category = _categories[index];
                        return PressableCard(
                          color: category.$3.withValues(alpha: 0.85),
                          onTap: () => widget.onQuickSearch(category.$4),
                          child: SizedBox(
                            height: 76,
                            child: Stack(
                              children: [
                                Positioned(
                                  right: -8,
                                  bottom: -12,
                                  child: Icon(
                                    category.$2,
                                    size: 82,
                                    color: Colors.black.withValues(alpha: 0.28),
                                  ),
                                ),
                                Text(
                                  category.$1,
                                  style: const TextStyle(
                                    fontFamily: AppFont.family,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                      childCount: _categories.length,
                    ),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      mainAxisSpacing: 10,
                      crossAxisSpacing: 10,
                      childAspectRatio: 1.65,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
