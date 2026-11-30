// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/track.dart';
import '../services/audio_player_service.dart';
import '../services/extractor_service.dart';
import '../services/history_manager.dart';
import 'app_theme.dart';
import 'widgets/kernl_logo.dart';
import 'widgets/shimmer.dart';
import 'widgets/track_tile.dart';

class SearchScreen extends StatefulWidget {
  final String seed;
  final ValueChanged<Track> onOpenVideo;
  final ValueChanged<Track> onOpenArtist;

  const SearchScreen({
    super.key,
    this.seed = '',
    required this.onOpenVideo,
    required this.onOpenArtist,
  });

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;

  final _history = HistoryManager.instance;
  List<String> _recent = <String>[];
  SearchSession? _searchSession;

  List<Track> _songs = <Track>[];
  List<Track> _videos = <Track>[];
  bool _searching = false;
  bool _debouncing = false;
  int _generation = 0;
  int _pendingSearches = 0;
  final List<String> _searchErrors = <String>[];

  /// 0 = all, 1 = songs, 2 = videos.
  int _filter = 0;

  static const _categories = <(String, IconData, Color, String)>[
    ('Official audio', Icons.audiotrack, Color(0xFF1DB954), 'official audio'),
    ('Lo-fi beats', Icons.bedtime_outlined, Color(0xFF27856A), 'lofi hip hop'),
    ('Remixes', Icons.graphic_eq, Color(0xFFBA5D07), 'remix'),
    ('Rick Astley', Icons.music_note, Color(0xFFE8115B), 'Rick Astley'),
    ('Live sessions', Icons.mic_none, Color(0xFF8D67AB), 'live session'),
    (
      'New releases',
      Icons.new_releases_outlined,
      Color(0xFF4A90E2),
      'new music'
    ),
  ];

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChange);
    unawaited(_loadRecent());
    if (widget.seed.trim().isNotEmpty) {
      _controller.text = widget.seed.trim();
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _runSearch(widget.seed.trim()),
      );
    }
  }

  @override
  void didUpdateWidget(covariant SearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.seed.trim().isNotEmpty && widget.seed != oldWidget.seed) {
      _controller.text = widget.seed.trim();
      _runSearch(widget.seed.trim());
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _cancelSearchSession();
    _focus.removeListener(_onFocusChange);
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (mounted) setState(() {});
  }

  Future<void> _loadRecent() async {
    await _history.getHistory(); // ensures local cache is ready
    if (!mounted) return;
    setState(() => _recent = _history.recentSearches);
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _cancelSearchSession();
    final term = value.trim();
    if (term.isEmpty) {
      _generation++;
      if (mounted) {
        setState(() {
          _songs = <Track>[];
          _videos = <Track>[];
          _searching = false;
          _debouncing = false;
          _pendingSearches = 0;
          _searchErrors.clear();
        });
      }
      return;
    }
    ++_generation;
    setState(() {
      _debouncing = true;
      _searching = true;
      _songs = <Track>[];
      _videos = <Track>[];
      _filter = 0;
      _pendingSearches = 2;
      _searchErrors.clear();
    });
    _debounce = Timer(const Duration(milliseconds: 320), () {
      _runSearch(term);
    });
  }

  Future<void> _runSearch(String query) async {
    final extractor = context.read<ExtractorService>();
    _debounce?.cancel();
    _cancelSearchSession();
    final generation = ++_generation;
    final term = query.trim();
    if (term.isEmpty) return;
    final session = extractor.beginSearch();
    _searchSession = session;

    if (mounted) {
      setState(() {
        _debouncing = false;
        _searching = true;
        _songs = <Track>[];
        _videos = <Track>[];
        _filter = 0;
        _pendingSearches = 2;
        _searchErrors.clear();
      });
    }
    unawaited(_history.addRecentSearch(term));

    // Progressive: each source paints its results as soon as it answers.
    // A new search bumps _generation, so stale results are ignored.
    unawaited(_collect(
      extractor.searchYouTubeMusic(term, session: session),
      generation,
      session: session,
      songs: true,
      sourceName: 'YouTube',
    ));
    unawaited(_collect(
      extractor.searchYouTubeMusic(
        '$term official video',
        session: session,
      ),
      generation,
      session: session,
      songs: false,
      sourceName: 'YouTube videos',
    ));
  }

  void _cancelSearchSession() {
    _searchSession?.cancel();
    _searchSession = null;
  }

  Future<void> _collect(
    Future<List<Track>> source,
    int generation, {
    required SearchSession session,
    required bool songs,
    required String sourceName,
  }) async {
    try {
      final tracks = await source;
      if (!mounted || generation != _generation) return;
      final filtered = songs
          ? tracks.where(context.read<ExtractorService>().isSongTrack).toList()
          : tracks.toList();
      setState(() {
        if (songs) {
          _songs = _dedupe(<Track>[..._songs, ...filtered]);
          // Pre-resolve stream URLs for the top 3 songs so they're ready
          // before the user taps. Low priority, cancelled on new search.
          unawaited(_prefetchSongUrls(_songs.take(3).toList(), generation));
        } else {
          _videos = _dedupe(<Track>[..._videos, ...filtered]);
        }
      });
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() => _searchErrors.add('$sourceName: $error'));
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() {
          _pendingSearches = (_pendingSearches - 1).clamp(0, 2);
          _searching = _pendingSearches > 0;
        });
        if (_pendingSearches == 0 && identical(_searchSession, session)) {
          session.close();
          _searchSession = null;
        }
      }
    }
  }

  /// Pre-resolves stream URLs for a small list of songs in the background.
  /// Cancelled implicitly by the generation check — a new search bumps
  /// `_generation`, so stale prefetches stop resolving.
  Future<void> _prefetchSongUrls(List<Track> tracks, int gen) async {
    final extractor = context.read<ExtractorService>();
    for (final track in tracks) {
      if (gen != _generation) return;
      try {
        await extractor.getStreamUrl(track);
      } catch (_) {
        // Prefetch is best-effort; failures don't block the UI.
      }
    }
  }

  List<Track> _dedupe(List<Track> tracks) {
    final seen = <String>{};
    return tracks
        .where((track) => seen.add('${track.source}|${track.id}'))
        .toList();
  }

  List<Track> get _results {
    switch (_filter) {
      case 1:
        return _songs;
      case 2:
        return _videos;
      default:
        final songIds = _songs.map((t) => '${t.source}|${t.id}').toSet();
        return <Track>[
          ..._songs,
          ..._videos.where((v) => !songIds.contains('${v.source}|${v.id}')),
        ];
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: AppColors.danger,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _play(Track track) {
    HapticFeedback.lightImpact();
    final player = context.read<AudioPlayerService>();
    final queue = _songs.isEmpty ? <Track>[track] : _songs;
    unawaited(player.playNow(track, context: queue));
  }

  void _playNext(Track track) {
    HapticFeedback.lightImpact();
    context.read<AudioPlayerService>().queueNext(track);
    _toast('Added next');
  }

  void _addToQueue(Track track) {
    HapticFeedback.lightImpact();
    context.read<AudioPlayerService>().enqueue(track);
    _toast('Added to queue');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Search', style: AppFont.heading),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: Container(
                height: 48,
                decoration: BoxDecoration(
                  color: AppColors.highlight,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  border: Border.all(
                    color: _focus.hasFocus
                        ? AppColors.secondaryText.withValues(alpha: 0.6)
                        : Colors.white.withValues(alpha: 0.06),
                  ),
                ),
                child: Row(
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(left: 14),
                      child: Icon(
                        Icons.search,
                        color: AppColors.secondaryText,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _controller,
                        focusNode: _focus,
                        onChanged: _onChanged,
                        onSubmitted: (value) {
                          _debounce?.cancel();
                          _runSearch(value);
                        },
                        style: const TextStyle(
                          fontFamily: AppFont.family,
                          color: AppColors.text,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                        cursorColor: AppColors.green,
                        decoration: const InputDecoration(
                          hintText: 'What do you want to play?',
                          hintStyle: TextStyle(
                            fontFamily: AppFont.family,
                            color: AppColors.tertiaryText,
                            fontSize: 13,
                          ),
                          border: InputBorder.none,
                        ),
                      ),
                    ),
                    if (_searching)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.green,
                            semanticsLabel:
                                _debouncing ? 'Preparing search' : 'Searching',
                          ),
                        ),
                      ),
                    if (_controller.text.isNotEmpty)
                      IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(
                          Icons.close,
                          color: AppColors.secondaryText,
                          size: 18,
                        ),
                        onPressed: () {
                          _controller.clear();
                          _onChanged('');
                          _focus.unfocus();
                        },
                      ),
                  ],
                ),
              ),
            ),
            if (_controller.text.trim().isEmpty)
              Expanded(child: _browseView())
            else
              Expanded(
                child: Column(
                  children: [
                    _filterChips(),
                    Expanded(child: _resultsView()),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _filterChips() {
    const labels = ['All', 'Songs', 'Videos'];
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(labels[i]),
                selected: _filter == i,
                showCheckmark: false,
                selectedColor: AppColors.text,
                backgroundColor: AppColors.highlight,
                side: BorderSide.none,
                labelStyle: TextStyle(
                  fontFamily: AppFont.family,
                  color: _filter == i ? Colors.black : AppColors.secondaryText,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
                onSelected: (_) {
                  HapticFeedback.selectionClick();
                  setState(() => _filter = i);
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _browseView() {
    return ListView(
      key: const PageStorageKey<String>('search_browse'),
      padding: const EdgeInsets.only(bottom: 110),
      children: [
        if (_recent.isNotEmpty) ...[
          const SectionTitle(title: 'Recent searches'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _recent.map((term) {
                return InputChip(
                  label: Text(
                    term,
                    style: const TextStyle(
                      fontFamily: AppFont.family,
                      fontSize: 11,
                      color: AppColors.text,
                    ),
                  ),
                  backgroundColor: AppColors.highlight,
                  side: BorderSide.none,
                  deleteIcon: const Icon(
                    Icons.close,
                    size: 14,
                    color: AppColors.secondaryText,
                  ),
                  onDeleted: () async {
                    HapticFeedback.selectionClick();
                    await _history.removeRecentSearch(term);
                    if (!mounted) return;
                    setState(() => _recent = _history.recentSearches);
                  },
                  onPressed: () {
                    _controller.text = term;
                    unawaited(_runSearch(term));
                  },
                );
              }).toList(),
            ),
          ),
        ],
        const SectionTitle(title: 'Browse all'),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          itemCount: _categories.length,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 1.7,
          ),
          itemBuilder: (context, index) {
            final item = _categories[index];
            return PressableCard(
              color: item.$3.withValues(alpha: 0.9),
              onTap: () {
                _controller.text = item.$4;
                unawaited(_runSearch(item.$4));
              },
              child: Stack(
                children: [
                  Positioned(
                    right: -12,
                    bottom: -14,
                    child: Icon(
                      item.$2,
                      size: 78,
                      color: Colors.black.withValues(alpha: 0.26),
                    ),
                  ),
                  Text(
                    item.$1,
                    style: const TextStyle(
                      fontFamily: AppFont.family,
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _resultsView() {
    if ((_searching || _debouncing) && _results.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 4),
            child: Text(
              _debouncing ? 'Getting things ready…' : 'Searching sources…',
              style: AppFont.caption.copyWith(
                color: AppColors.secondaryText,
              ),
            ),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.only(bottom: 110),
              itemCount: 8,
              itemBuilder: (_, __) => const TrackRowSkeleton(),
            ),
          ),
        ],
      );
    }
    if (!_searching && _results.isEmpty) {
      final total = _songs.length + _videos.length;
      if (total > 0 && _filter != 0) {
        return EmptyState(
          logo: KernlLogo(size: 80, rounded: false),
          title: 'Nothing in this filter',
          message: 'There are $total results in other tabs.',
          action: GreenButton(
            label: 'Show all results',
            icon: Icons.apps,
            compact: true,
            onPressed: () => setState(() => _filter = 0),
          ),
        );
      }
      final unavailable = _searchErrors.isNotEmpty;
      final debugDetail = kDebugMode && _searchErrors.isNotEmpty
          ? '\n\n${_searchErrors.take(3).join('\n')}'
          : '';
      return EmptyState(
        logo: KernlLogo(size: 80, rounded: false),
        title: unavailable ? 'Search unavailable' : 'No results',
        message: unavailable
            ? 'A music source did not respond. Check your connection and try again.$debugDetail'
            : 'Try a different spelling or a shorter search.',
        action: unavailable
            ? GreenButton(
                label: 'Try again',
                icon: Icons.refresh,
                compact: true,
                onPressed: () {
                  if (_controller.text.trim().isNotEmpty) {
                    unawaited(_runSearch(_controller.text.trim()));
                  }
                },
              )
            : null,
      );
    }

    return Consumer<AudioPlayerService>(
      builder: (context, player, _) {
        return ListView.builder(
          key: const PageStorageKey<String>('search_results'),
          padding: const EdgeInsets.only(bottom: 110),
          itemCount: _results.length + 1 + (_searching ? 2 : 0),
          itemBuilder: (context, index) {
            if (index == 0) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                child: Text(
                  '${_results.length} results  •  ${_songs.length} songs'
                  '  •  ${_videos.length} videos',
                  style: AppFont.caption.copyWith(
                    color: AppColors.secondaryText,
                  ),
                ),
              );
            }
            final row = index - 1;
            if (row >= _results.length) return const TrackRowSkeleton();
            final track = _results[row];
            return TrackTile(
              track: track,
              isCurrent: player.isCurrent(track),
              isQueued: player.isQueued(track),
              onTap: () => _play(track),
              onPlayNow: () => _play(track),
              onPlayNext: () => _playNext(track),
              onAddToQueue: () => _addToQueue(track),
              onOpenArtist: track.source == 'youtube'
                  ? () => widget.onOpenArtist(track)
                  : null,
              onWatch: track.source == 'youtube'
                  ? () => widget.onOpenVideo(track)
                  : null,
            );
          },
        );
      },
    );
  }
}
