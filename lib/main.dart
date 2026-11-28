import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'services/audio_player_service.dart';
import 'services/extractor_service.dart';
import 'services/history_manager.dart';
import 'services/media_session_service.dart';
import 'services/temp_file_manager.dart';
import 'ui/app_theme.dart';
import 'ui/home_screen.dart';
import 'ui/player_screen.dart';
import 'ui/queue_screen.dart';
import 'ui/search_screen.dart';
import 'ui/settings_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Lock-screen, Control Center, Bluetooth and car media controls all speak
  // through one audio session + media session.
  final session = await AudioSession.instance;
  await session.configure(const AudioSessionConfiguration.music());
  await session.setActive(true);

  final extractor = ExtractorService();
  final history = HistoryManager.instance;
  final player = AudioPlayerService(
    extractor: extractor,
    history: history,
    session: session,
  );

  await AudioService.init(
    builder: () => KernlAudioHandler(
      player: player,
      extractor: extractor,
      history: history,
    ),
    config: const AudioServiceConfig(
      fastForwardInterval: Duration(seconds: 10),
      rewindInterval: Duration(seconds: 10),
    ),
  );

  runApp(
    KernlApp(
      session: session,
      extractor: extractor,
      history: history,
      player: player,
    ),
  );
}

class KernlApp extends StatelessWidget {
  final AudioSession session;
  final ExtractorService extractor;
  final HistoryManager history;
  final AudioPlayerService player;

  const KernlApp({
    super.key,
    required this.session,
    required this.extractor,
    required this.history,
    required this.player,
  });

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<AudioSession>.value(value: session),
        Provider<ExtractorService>.value(value: extractor),
        Provider<HistoryManager>.value(value: history),
        Provider<TempFileManager>.value(value: TempFileManager.instance),
        Provider<AudioPlayerService>.value(value: player),
      ],
      child: MaterialApp(
        title: 'Kernl 2.0',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          brightness: Brightness.dark,
          scaffoldBackgroundColor: AppColors.background,
          primaryColor: AppColors.green,
          colorScheme: ColorScheme.fromSeed(
            seedColor: AppColors.green,
            brightness: Brightness.dark,
          ),
          appBarTheme: const AppBarTheme(
            backgroundColor: AppColors.background,
            elevation: 0,
            titleTextStyle: TextStyle(
              color: AppColors.text,
              fontSize: 20,
              fontWeight: FontWeight.w800,
            ),
          ),
          iconTheme: const IconThemeData(color: AppColors.text),
          textTheme: const TextTheme(
            bodyMedium: TextStyle(color: AppColors.text),
          ),
        ),
        home: const AppShell(),
      ),
    );
  }
}

/// New app shell: immersive pages, floating mini-player, compact bottom nav.
class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _index = 0;
  String _searchSeed = '';
  int _searchNonce = 0;
  StreamSubscription<String>? _errorSubscription;

  @override
  void initState() {
    super.initState();
    _errorSubscription =
        context.read<AudioPlayerService>().errorStream.listen(_showError);
  }

  @override
  void dispose() {
    _errorSubscription?.cancel();
    super.dispose();
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: AppColors.danger,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      _showError('Playback failed: $e');
    }
  }

  void _quickSearch(String query) {
    setState(() {
      _searchSeed = query;
      _searchNonce++;
      _index = 1;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: IndexedStack(
        index: _index,
        children: [
          HomeScreen(
            onSearchTap: () => setState(() => _index = 1),
            onQuickSearch: _quickSearch,
          ),
          SearchScreen(key: ValueKey(_searchNonce), seed: _searchSeed),
          const PlayerScreen(),
          const QueueScreen(),
          const SettingsScreen(),
        ],
      ),
      bottomNavigationBar: Consumer<AudioPlayerService>(
        builder: (context, player, _) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (player.currentTrack != null) _miniPlayer(player),
              Theme(
                data: Theme.of(context).copyWith(
                  navigationBarTheme: NavigationBarThemeData(
                    backgroundColor: AppColors.background,
                    indicatorColor: const Color(0x331ED760),
                    surfaceTintColor: Colors.transparent,
                    iconTheme:
                        WidgetStateProperty.resolveWith<IconThemeData>((states) {
                      final selected = states.contains(WidgetState.selected);
                      return IconThemeData(
                        color: selected ? AppColors.green : AppColors.faint,
                        size: selected ? 22 : 21,
                      );
                    }),
                    labelTextStyle:
                        WidgetStateProperty.resolveWith<TextStyle>((states) {
                      final selected = states.contains(WidgetState.selected);
                      return TextStyle(
                        color: selected ? AppColors.green : AppColors.faint,
                        fontSize: 10,
                        fontWeight:
                            selected ? FontWeight.w800 : FontWeight.w600,
                      );
                    }),
                  ),
                ),
                child: NavigationBar(
                  selectedIndex: _index,
                  onDestinationSelected: (index) {
                    setState(() => _index = index);
                  },
                  labelBehavior:
                      NavigationDestinationLabelBehavior.alwaysShow,
                  destinations: const [
                    NavigationDestination(
                      icon: Icon(Icons.home_outlined),
                      selectedIcon: Icon(Icons.home),
                      label: 'Home',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.search_outlined),
                      selectedIcon: Icon(Icons.search),
                      label: 'Search',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.play_circle_outline),
                      selectedIcon: Icon(Icons.play_circle),
                      label: 'Player',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.queue_music_outlined),
                      selectedIcon: Icon(Icons.queue_music),
                      label: 'Queue',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.settings_outlined),
                      selectedIcon: Icon(Icons.settings),
                      label: 'Settings',
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _miniPlayer(AudioPlayerService player) {
    final track = player.currentTrack!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
      child: KernlCard(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        onTap: () => setState(() => _index = 2),
        color: AppColors.surfaceRaised,
        child: Column(
          children: [
            _miniProgress(player),
            const SizedBox(height: 6),
            Row(
              children: [
                TrackArtwork(url: track.artworkUrl, size: 42, radius: 8),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.text,
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        track.artist,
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
                IconButton(
                  icon: Icon(
                    player.isPlaying ? Icons.pause : Icons.play_arrow,
                    color: AppColors.green,
                    size: 26,
                  ),
                  onPressed: () => _run(player.togglePlayPause),
                ),
                IconButton(
                  icon: const Icon(Icons.skip_next,
                      color: AppColors.text, size: 22),
                  onPressed: () => _run(player.skipCurrent),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _miniProgress(AudioPlayerService player) {
    return StreamBuilder<Duration>(
      stream: player.positionStream,
      initialData: Duration.zero,
      builder: (context, snapshot) {
        final total = player.duration.inMilliseconds;
        final played = snapshot.data?.inMilliseconds ?? 0;
        final value = total > 0 ? (played / total).clamp(0.0, 1.0) : 0.0;
        return ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: SizedBox(
            height: 3,
            child: LinearProgressIndicator(
              value: value,
              backgroundColor: AppColors.divider,
              valueColor: const AlwaysStoppedAnimation(AppColors.green),
            ),
          ),
        );
      },
    );
  }
}
