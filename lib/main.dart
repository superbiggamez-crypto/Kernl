import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'services/audio_player_service.dart';
import 'services/extractor_service.dart';
import 'services/history_manager.dart';
import 'services/smart_dj.dart';
import 'services/temp_file_manager.dart';
import 'ui/player_screen.dart';
import 'ui/queue_screen.dart';
import 'ui/search_screen.dart';
import 'ui/settings_screen.dart';

void main() {
  runApp(const KernlApp());
}

class KernlApp extends StatelessWidget {
  const KernlApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        // Real data sources — wired once, shared everywhere.
        Provider<ExtractorService>(create: (_) => ExtractorService()),
        Provider<TempFileManager>(create: (_) => TempFileManager.instance),
        Provider<HistoryManager>(create: (_) => HistoryManager.instance),
        ProxyProvider3<ExtractorService, HistoryManager, TempFileManager,
            SmartDJ>(
          create: (_) =>
              SmartDJ(extractor: _.read<ExtractorService>(), history: _.read<HistoryManager>()),
          update: (_, ex, hist, tf, smart) =>
              SmartDJ(extractor: ex, history: hist),
        ),
        ProxyProvider3<ExtractorService, HistoryManager, TempFileManager,
            AudioPlayerService>(
          create: (_) => AudioPlayerService(
            extractor: _.read<ExtractorService>(),
            history: _.read<HistoryManager>(),
            tempFiles: _.read<TempFileManager>(),
          ),
          update: (_, ex, hist, tf, player) =>
              AudioPlayerService(extractor: ex, history: hist, tempFiles: tf),
        ),
      ],
      child: MaterialApp(
        title: 'Kernl 2.0',
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark().copyWith(
          scaffoldBackgroundColor: Colors.black,
          appBarTheme: const AppBarTheme(backgroundColor: Colors.black, elevation: 0),
        ),
        home: const HomeScreen(),
      ),
    );
  }
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Kernl 2.0'),
          bottom: const TabBar(
            tabs: [
              Tab(icon: Icon(Icons.search), text: 'Search'),
              Tab(icon: Icon(Icons.play_circle), text: 'Player'),
              Tab(icon: Icon(Icons.queue_music), text: 'Queue'),
              Tab(icon: Icon(Icons.settings), text: 'Settings'),
            ],
          ),
        ),
        body: const TabBarView(
          children: [SearchScreen(), PlayerScreen(), QueueScreen(), SettingsScreen()],
        ),
      ),
    );
  }
}
