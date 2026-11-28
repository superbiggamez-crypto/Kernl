import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:provider/provider.dart';

import 'services/audio_player_service.dart';
import 'services/extractor_service.dart';
import 'services/history_manager.dart';
import 'services/temp_file_manager.dart';
import 'ui/app_theme.dart';
import 'ui/player_screen.dart';
import 'ui/queue_screen.dart';
import 'ui/search_screen.dart';
import 'ui/settings_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Enables lock-screen controls + uninterrupted playback with the screen off.
  await JustAudioBackground.init(
    androidNotificationChannelId: 'com.example.kernlflutter.audio',
    androidNotificationChannelName: 'Kernl playback',
    androidNotificationOngoing: true,
    androidStopForegroundOnPause: false,
  );

  final session = await AudioSession.instance;
  await session.configure(const AudioSessionConfiguration.music());
  await session.setActive(true);

  runApp(KernlApp(session: session));
}

class KernlApp extends StatelessWidget {
  final AudioSession session;

  const KernlApp({super.key, required this.session});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<AudioSession>.value(value: session),
        Provider<ExtractorService>(create: (_) => ExtractorService()),
        Provider<TempFileManager>(create: (_) => TempFileManager.instance),
        Provider<HistoryManager>(create: (_) => HistoryManager.instance),
        ProxyProvider2<ExtractorService, HistoryManager, AudioPlayerService>(
          create: (context) => AudioPlayerService(
            extractor: context.read<ExtractorService>(),
            history: context.read<HistoryManager>(),
            session: context.read<AudioSession>(),
          ),
          update: (_, extractor, history, previous) =>
              previous ??
              AudioPlayerService(
                extractor: extractor,
                history: history,
                session: session,
              ),
        ),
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
        home: const HomeScreen(),
      ),
    );
  }
}

/// Spotify-style shell: full-page tabs, a persistent mini-player, and a
/// bottom navigation bar.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _index = 0;
  StreamSubscription<String>? _errorSubscription;

  static const _pages = [
    SearchScreen(),
    PlayerScreen(),
    QueueScreen(),
    SettingsScreen(),
  ];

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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: IndexedStack(index: _index, children: _pages),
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
                    indicatorColor: const Color(0x331DB954),
                    iconTheme:
                        WidgetStateProperty.resolveWith<IconThemeData>((states) {
                      final selected = states.contains(WidgetState.selected);
                      return IconThemeData(
                        color: selected ? AppColors.green : AppColors.faint,
                        size: selected ? 23 : 22,
                      );
                    }),
                    labelTextStyle:
                        WidgetStateProperty.resolveWith<TextStyle>((states) {
                      final selected = states.contains(WidgetState.selected);
                      return TextStyle(
                        color: selected ? AppColors.green : AppColors.faint,
                        fontSize: 10,
                        fontWeight:
                            selected ? FontWeight.w800 : FontWeight.w500,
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
    return Container(
      decoration: const BoxDecoration(
        color: AppColors.surfaceLight,
        border: Border(top: BorderSide(color: Color(0xFF2A2A2A))),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _miniProgress(player),
            ListTile(
              minVerticalPadding: 8,
              leading: TrackArtwork(url: track.artworkUrl, size: 46, radius: 6),
              title: Text(
                track.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.text,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              subtitle: Text(
                track.artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: AppColors.muted, fontSize: 11),
              ),
              onTap: () => setState(() => _index = 1),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: Icon(
                      player.isPlaying ? Icons.pause : Icons.play_arrow,
                      color: AppColors.green,
                      size: 28,
                    ),
                    onPressed: () => _run(player.togglePlayPause),
                  ),
                  IconButton(
                    icon: const Icon(Icons.skip_next, color: AppColors.text),
                    onPressed: () => _run(player.skipCurrent),
                  ),
                ],
              ),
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
        return SizedBox(
          height: 2,
          child: LinearProgressIndicator(
            value: value,
            backgroundColor: Colors.transparent,
            valueColor: const AlwaysStoppedAnimation(AppColors.green),
          ),
        );
      },
    );
  }
}
