import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/history_entry.dart';
import '../models/track.dart';
import '../services/audio_player_service.dart';
import '../services/history_manager.dart';
import 'app_theme.dart';

/// Discover home: a Spotify/YouTube-Music-style landing surface built from
/// real local play history and one-tap search shortcuts.
class HomeScreen extends StatefulWidget {
  final VoidCallback onSearchTap;
  final ValueChanged<String> onQuickSearch;

  const HomeScreen({
    super.key,
    required this.onSearchTap,
    required this.onQuickSearch,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _history = HistoryManager.instance;
  List<PlayHistoryEntry> _recent = [];
  bool _loading = true;

  static const _quickSearches = [
    ('Official audio', 'official audio'),
    ('Lo-fi beats', 'lofi hip hop'),
    ('Rick Astley', 'Rick Astley'),
    ('Remixes', 'remix'),
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final entries = await _history.getHistory();
    if (!mounted) return;
    setState(() {
      _recent = entries.take(12).toList();
      _loading = false;
    });
  }

  String get _greeting {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'Good morning';
    if (hour < 18) return 'Good afternoon';
    return 'Good evening';
  }

  Track _trackFromEntry(PlayHistoryEntry entry) => Track(
        id: entry.id,
        source: entry.source,
        title: entry.title,
        artist: entry.artist,
        artworkUrl: entry.artworkUrl,
        streamUrl: '',
        duration: Duration(seconds: entry.durationSeconds),
      );

  Future<void> _playRecent(PlayHistoryEntry entry) async {
    final player = context.read<AudioPlayerService>();
    final all = _recent.map(_trackFromEntry).toList();
    try {
      await player.playNow(_trackFromEntry(entry), context: all);
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Playback failed: $e'),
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
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 0),
                child: Row(
                  children: [
                    const BrandMark(size: 38),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'KERNL',
                            style: TextStyle(
                              color: AppColors.text,
                              fontSize: 20,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 2,
                            ),
                          ),
                          Text(
                            '2.0 · ad-free listening',
                            style: TextStyle(
                              color: AppColors.faint,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 7),
                      decoration: const BoxDecoration(
                        color: AppColors.surfaceLight,
                        shape: BoxShape.rectangle,
                        borderRadius:
                            BorderRadius.all(Radius.circular(AppRadius.pill)),
                      ),
                      child: const Text(
                        'BETA',
                        style: TextStyle(
                          color: AppColors.green,
                          fontSize: 10,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.2,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 22, 18, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _greeting,
                      style: const TextStyle(
                        color: AppColors.text,
                        fontSize: 28,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.8,
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'What do you want to hear?',
                      style: TextStyle(color: AppColors.muted, fontSize: 13),
                    ),
                    const SizedBox(height: 16),
                    InkWell(
                      onTap: widget.onSearchTap,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                      child: Container(
                        height: 52,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceLight,
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                          border: Border.all(color: AppColors.divider),
                        ),
                        child: Row(
                          children: const [
                            Icon(Icons.search, color: AppColors.muted),
                            SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                'Songs, artists, videos…',
                                style: TextStyle(
                                  color: AppColors.faint,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                            Icon(Icons.tune, color: AppColors.green, size: 18),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SliverToBoxAdapter(child: SectionHeader(title: 'Quick picks')),
            SliverToBoxAdapter(
              child: SizedBox(
                height: 52,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  itemCount: _quickSearches.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, index) {
                    final item = _quickSearches[index];
                    return PillButton(
                      label: item.$1.toUpperCase(),
                      icon: Icons.trending_up,
                      compact: true,
                      onPressed: () => widget.onQuickSearch(item.$2),
                    );
                  },
                ),
              ),
            ),

            SliverToBoxAdapter(
              child: SectionHeader(
                title: 'Jump back in',
                action: _recent.isEmpty
                    ? null
                    : Text(
                        '${_recent.length}',
                        style: const TextStyle(
                          color: AppColors.faint,
                          fontSize: 12,
                        ),
                      ),
              ),
            ),
            if (_loading)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(
                    child: CircularProgressIndicator(color: AppColors.green),
                  ),
                ),
              )
            else if (_recent.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: KernlCard(
                    child: Row(
                      children: const [
                        Icon(Icons.history, color: AppColors.green, size: 28),
                        SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Nothing here yet',
                                style: TextStyle(
                                  color: AppColors.text,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              SizedBox(height: 4),
                              Text(
                                'Play something and it will show up here.',
                                style: TextStyle(
                                  color: AppColors.faint,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else
              SliverToBoxAdapter(
                child: SizedBox(
                  height: 232,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    itemCount: _recent.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 12),
                    itemBuilder: (context, index) {
                      final entry = _recent[index];
                      return SizedBox(
                        width: 148,
                        child: KernlCard(
                          padding: const EdgeInsets.all(10),
                          onTap: () => _playRecent(entry),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              TrackArtwork(
                                url: entry.artworkUrl,
                                size: 126,
                                radius: 10,
                              ),
                              const SizedBox(height: 10),
                              Text(
                                entry.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AppColors.text,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                entry.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AppColors.muted,
                                  fontSize: 10,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),

            const SliverToBoxAdapter(child: SectionHeader(title: 'Sources')),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18),
                child: Row(
                  children: [
                    Expanded(
                      child: KernlCard(
                        onTap: () =>
                            widget.onQuickSearch('official music video'),
                        child: const Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.music_video,
                                color: Color(0xFFFF8A80), size: 24),
                            SizedBox(height: 12),
                            Text(
                              'YouTube',
                              style: TextStyle(
                                color: AppColors.text,
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            SizedBox(height: 3),
                            Text(
                              'Songs + watch videos',
                              style: TextStyle(
                                color: AppColors.faint,
                                fontSize: 10,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: KernlCard(
                        onTap: () => widget.onQuickSearch('soundcloud'),
                        child: const Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.cloud,
                                color: Color(0xFFFFAB91), size: 24),
                            SizedBox(height: 12),
                            Text(
                              'SoundCloud',
                              style: TextStyle(
                                color: AppColors.text,
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            SizedBox(height: 3),
                            Text(
                              'Audio-only tracks',
                              style: TextStyle(
                                color: AppColors.faint,
                                fontSize: 10,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 100)),
          ],
        ),
      ),
    );
  }
}
