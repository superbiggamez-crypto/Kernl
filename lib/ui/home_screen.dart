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
    ('Indie', Icons.album_outlined, Color(0xFFBA5D07), 'indie music'),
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
                    padding: const EdgeInsets.fromLTRB(16, 18, 12, 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        KernlLogo(size: 32, rounded: false),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _greeting,
                                style: AppFont.heading.copyWith(fontSize: 23),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'A little something for your ears.',
                                style: AppFont.caption,
                              ),
                            ],
                          ),
                        ),
                        IconButton.filledTonal(
                          tooltip: 'Search music',
                          style: IconButton.styleFrom(
                            backgroundColor: AppColors.highlight,
                            foregroundColor: AppColors.text,
                          ),
                          icon: const Icon(Icons.search_rounded),
                          onPressed: widget.onOpenSearch,
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          tooltip: 'Settings',
                          icon: const Icon(Icons.settings_outlined),
                          onPressed: widget.onOpenSettings,
                        ),
                      ],
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 2),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final mood in const <(String, String, IconData)>[
                            ('Made for you', 'music', Icons.auto_awesome),
                            ('Chill', 'lofi chill', Icons.nightlight_round),
                            ('Focus', 'focus music', Icons.bolt_rounded),
                            ('New music', 'new music', Icons.fiber_new),
                          ])
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ActionChip(
                                avatar: Icon(mood.$3, size: 16),
                                label: Text(mood.$1),
                                onPressed: () => widget.onQuickSearch(mood.$2),
                                backgroundColor: AppColors.highlight,
                                side: BorderSide.none,
                                shape: const StadiumBorder(),
                                labelStyle: AppFont.caption.copyWith(
                                  color: AppColors.text,
                                  fontWeight: FontWeight.w600,
                                ),
                                visualDensity: VisualDensity.compact,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                    child: !_loaded
                        ? const SizedBox(
                            height: 212,
                            child: Center(child: CircularProgressIndicator()),
                          )
                        : _recent.isEmpty
                            ? _FirstListenCard(
                                onTap: widget.onOpenSearch,
                              )
                            : _ContinueListeningCard(
                                track: _track(_recent.first),
                                onTap: () => unawaited(_play(_recent.first)),
                              ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.06),
                        ),
                      ),
                      child: const DjOrb(),
                    ),
                  ),
                ),
                if (_recent.length > 1)
                  SliverToBoxAdapter(
                    child: Shelf(
                      title: 'Recently played',
                      cards: _recent.skip(1).take(12).map((entry) {
                        final track = _track(entry);
                        return ShelfCard(
                          artworkUrl: track.artworkUrl,
                          title: track.displayTitle,
                          subtitle: track.displayArtist,
                          accent: AppColors.highlight,
                          onTap: () => unawaited(_play(entry)),
                        );
                      }).toList(),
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
                SliverToBoxAdapter(
                  child: SectionTitle(
                    title: 'Explore by mood',
                    padding: const EdgeInsets.fromLTRB(16, 26, 16, 12),
                  ),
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

class _ContinueListeningCard extends StatelessWidget {
  const _ContinueListeningCard({
    required this.track,
    required this.onTap,
  });

  final Track track;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Color>(
      future: ArtworkPalette.instance.colorFor(track.artworkUrl),
      initialData: AppColors.highlight,
      builder: (context, snapshot) {
        final tint = ArtworkPalette.instance.tint(
          snapshot.data ?? AppColors.highlight,
          0.72,
        );
        return PressableCard(
          color: tint,
          padding: EdgeInsets.zero,
          radius: 18,
          onTap: onTap,
          child: SizedBox(
            height: 204,
            width: double.infinity,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final artworkSize = (constraints.maxWidth * 0.4)
                      .clamp(112.0, 144.0)
                      .toDouble();
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              Color.lerp(tint, Colors.white, 0.08)!,
                              AppColors.background,
                            ],
                          ),
                        ),
                      ),
                      Positioned(
                        right: 12,
                        top: (constraints.maxHeight - artworkSize) / 2,
                        child: Transform.rotate(
                          angle: 0.055,
                          child: Container(
                            decoration: BoxDecoration(
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.32),
                                  blurRadius: 18,
                                  offset: const Offset(0, 10),
                                ),
                              ],
                            ),
                            child: CachedArtwork(
                              url: track.artworkUrl,
                              size: artworkSize,
                              radius: 10,
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          18,
                          16,
                          artworkSize + 18,
                          16,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'YOUR RECENT ROTATION',
                              style: AppFont.eyebrow.copyWith(
                                color: Colors.white.withValues(alpha: 0.76),
                              ),
                            ),
                            const Spacer(),
                            Text(
                              track.displayTitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: AppFont.heading.copyWith(
                                fontSize: 22,
                                height: 1.05,
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              track.displayArtist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppFont.caption.copyWith(
                                color: Colors.white.withValues(alpha: 0.8),
                              ),
                            ),
                            const Spacer(),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.play_circle_fill_rounded,
                                  color: AppColors.greenPressed,
                                  size: 30,
                                ),
                                const SizedBox(width: 7),
                                Text(
                                  'Play again',
                                  style:
                                      AppFont.rowTitle.copyWith(fontSize: 12),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}

class _FirstListenCard extends StatelessWidget {
  const _FirstListenCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return PressableCard(
      color: AppColors.highlight,
      padding: const EdgeInsets.all(18),
      radius: 16,
      onTap: onTap,
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: AppColors.green.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(
              Icons.headphones_rounded,
              color: AppColors.green,
              size: 28,
            ),
          ),
          const SizedBox(width: 14),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Your next favorite starts here', style: AppFont.rowTitle),
                SizedBox(height: 4),
                Text('Search millions of tracks and press play.',
                    style: AppFont.caption),
              ],
            ),
          ),
          const Icon(Icons.arrow_forward, color: AppColors.secondaryText),
        ],
      ),
    );
  }
}
