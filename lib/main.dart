// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:path_provider/path_provider.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'models/track.dart';
import 'services/audio_player_service.dart';
import 'services/dj/dj_config.dart';
import 'services/dj/dj_controller.dart';
import 'services/dj/dj_memory.dart';
import 'services/dj/dj_secret_service.dart';
import 'services/extractor_service.dart';
import 'services/history_manager.dart';
import 'services/import/import_service.dart';
import 'services/media_session_service.dart';
import 'services/playlist_storage.dart';
import 'services/temp_file_manager.dart';
import 'ui/app_theme.dart';
import 'ui/home_screen.dart';
import 'ui/library_screen.dart';
import 'ui/player_screen.dart';
import 'ui/queue_screen.dart';
import 'ui/search_screen.dart';
import 'ui/settings_screen.dart';
import 'ui/video_player_screen.dart';
import 'ui/widgets/mini_player.dart';
import 'ui/import_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Only the audio/media-session handshake happens before the first frame.
  // History, artwork and temp-file cleanup are started after the UI is up.
  final session = await AudioSession.instance;
  await session.configure(
    const AudioSessionConfiguration.music().copyWith(
      avAudioSessionRouteSharingPolicy:
          AVAudioSessionRouteSharingPolicy.longFormAudio,
    ),
  );

  final extractor = ExtractorService();
  await extractor.loadSettings();

  // Copy the bundled Kernl logo to app documents so it can be used as
  // lock-screen artwork when a track has no artwork.
  final logoData = await rootBundle.load('assets/branding/kernl_logo.png');
  final logoDir = await getApplicationDocumentsDirectory();
  final logoFile = File('${logoDir.path}/kernl_logo.png');
  await logoFile.writeAsBytes(logoData.buffer.asUint8List());
  KernlAudioHandler.logoFilePath = logoFile.path;

  // Handle incoming kernl:// URLs (e.g. kernl://play?id=..., kernl://import?url=...)
  final urlController = StreamController<String>.broadcast();
  final urlChannel = MethodChannel('com.kernl.url_handler');
  urlChannel.setMethodCallHandler((call) async {
    if (call.method == 'onUrl') {
      urlController.add(call.arguments as String);
      return null;
    }
    return null;
  });

  final history = HistoryManager.instance;
  final storage = PlaylistStorage.instance;
  final importService = ImportService(
    extractor: extractor,
    storage: storage,
  );
  final tempFiles = TempFileManager.instance;
  final player = AudioPlayerService(
    extractor: extractor,
    history: history,
    session: session,
  );
  final handler = KernlAudioHandler(
    player: player,
    extractor: extractor,
    history: history,
  );

  final djConfig = DjConfig();
  final djSecrets = DjSecretService();
  final dj = DjController(
    player: player,
    extractor: extractor,
    config: djConfig,
    secrets: djSecrets,
    memory: DjMemory(),
  );

  await AudioService.init(
    builder: () => handler,
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'com.example.kernlFlutter.audio',
      androidNotificationChannelName: 'Kernl playback',
    ),
  );

  runApp(
    MultiProvider(
      providers: [
        Provider<ExtractorService>.value(value: extractor),
        ChangeNotifierProvider<HistoryManager>.value(value: history),
        Provider<TempFileManager>.value(value: tempFiles),
        Provider<PlaylistStorage>.value(value: storage),
        Provider<ImportService>.value(value: importService),
        ChangeNotifierProvider<AudioPlayerService>.value(value: player),
        ChangeNotifierProvider<DjConfig>.value(value: djConfig),
        ChangeNotifierProvider<DjController>.value(value: dj),
      ],
      child: KernlApp(
        handler: handler,
        extractor: extractor,
        player: player,
        tempFiles: tempFiles,
        importService: importService,
        urlController: urlController,
        history: history,
      ),
    ),
  );

  // Deferred so first frame/playback never waits on Keychain, TTS, or network.
  WidgetsBinding.instance
      .addPostFrameCallback((_) => unawaited(dj.init()));
}

class KernlApp extends StatefulWidget {
  final KernlAudioHandler handler;
  final ExtractorService extractor;
  final AudioPlayerService player;
  final TempFileManager tempFiles;
  final ImportService importService;
  final StreamController<String> urlController;
  final HistoryManager history;

  const KernlApp({
    super.key,
    required this.handler,
    required this.extractor,
    required this.player,
    required this.tempFiles,
    required this.importService,
    required this.urlController,
    required this.history,
  });

  @override
  State<KernlApp> createState() => _KernlAppState();
}

class _KernlAppState extends State<KernlApp> {
  final List<GlobalKey<NavigatorState>> _navigatorKeys = [
    GlobalKey<NavigatorState>(debugLabel: 'home_nav'),
    GlobalKey<NavigatorState>(debugLabel: 'search_nav'),
    GlobalKey<NavigatorState>(debugLabel: 'library_nav'),
  ];

  StreamSubscription<String>? _errorSubscription;
  int _tab = 0;
  String _searchSeed = '';
  int _searchNonce = 0;
  String? _clipboardImportUrl;
  bool _clipboardShown = false;

  @override
  void initState() {
    super.initState();
    _errorSubscription = widget.player.errorStream.listen(_showError);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.tempFiles.startCleanup();
      unawaited(context.read<HistoryManager>().getHistory());
      widget.extractor.startInstanceDiscovery();
      _checkClipboard();
      _showClipboardBanner();
    });
  }

  Future<void> _checkClipboard() async {
    if (_clipboardShown) return;
    try {
      final clipboard = await Clipboard.getData('text/plain');
      final text = clipboard?.text?.trim();
      if (text == null || text.isEmpty) return;
      final uri = Uri.tryParse(text);
      if (uri == null) return;
      // Check if any registered fetcher can handle this URL
      final hasHandler = _anyFetcherHandles(uri);
      if (hasHandler) {
        setState(() => _clipboardImportUrl = text);
      }
    } catch (_) {}
  }

  bool _anyFetcherHandles(Uri uri) {
    // YouTube
    final ytHosts = <String>['www.youtube.com', 'youtube.com', 'm.youtube.com', 'music.youtube.com', 'youtu.be'];
    if (ytHosts.contains(uri.host.toLowerCase())) {
      final hasList = uri.queryParameters.containsKey('list');
      if (hasList) return true;
    }
    // SoundCloud
    final scHosts = <String>['soundcloud.com', 'www.soundcloud.com', 'm.soundcloud.com', 'on.soundcloud.com'];
    if (scHosts.contains(uri.host.toLowerCase())) return true;
    return false;
  }

  String textFromUri(Uri uri) => uri.toString();

  void _showClipboardBanner() {
    if (_clipboardImportUrl == null || _clipboardShown) return;
    _clipboardShown = true;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Text('Import playlist from clipboard? '),
            TextButton(
              onPressed: () {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
                unawaited(_navigateToImport(_clipboardImportUrl!));
              },
              child: const Text('Import'),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: () => ScaffoldMessenger.of(context).hideCurrentSnackBar(),
              child: const Text('Dismiss'),
            ),
          ],
        ),
        backgroundColor: AppColors.highlight,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 5),
      ),
    );
  }

  Future<void> _navigateToImport(String url) async {
    setState(() => _clipboardImportUrl = null);
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ImportScreen(
          importService: widget.importService,
          initialUrl: url,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _errorSubscription?.cancel();
    unawaited(widget.handler.close());
    widget.tempFiles.dispose();
    widget.extractor.dispose();
    unawaited(widget.player.dispose());
    super.dispose();
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: AppColors.danger,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
      ),
    );
  }

  void _selectTab(int index, {String? searchSeed}) {
    HapticFeedback.selectionClick();
    if (index == 1 && searchSeed != null) {
      _searchSeed = searchSeed;
      _searchNonce++;
    }
    if (_tab == index) {
      _navigatorKeys[index].currentState?.popUntil((route) => route.isFirst);
      return;
    }
    setState(() => _tab = index);
  }

  NavigatorState? get _activeNavigator => _navigatorKeys[_tab].currentState;

  Future<void> _openVideo(Track track) async {
    final navigator = _activeNavigator;
    if (navigator == null) return;
    await navigator.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => VideoPlayerScreen(
          track: track,
          extractor: context.read<ExtractorService>(),
          mainPlayer: context.read<AudioPlayerService>(),
        ),
      ),
    );
  }

  Future<void> _openQueue() async {
    final navigator = _activeNavigator;
    if (navigator == null) return;
    await navigator.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => QueueScreen(onOpenPlayer: _openPlayer),
      ),
    );
  }

  Future<void> _openPlayer() async {
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: false,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => SizedBox(
        height: MediaQuery.of(sheetContext).size.height * 0.97,
        child: PlayerScreen(
          onOpenQueue: () {
            Navigator.of(sheetContext).pop();
            unawaited(_openQueue());
          },
          onOpenVideo: (track) {
            Navigator.of(sheetContext).pop();
            unawaited(_openVideo(track));
          },
        ),
      ),
    );
  }

  Route<dynamic> _tabRoute(int tab, RouteSettings settings) {
    Widget page;
    switch (tab) {
      case 0:
        page = HomeScreen(
          onOpenSettings: () => _navigatorKeys[0].currentState?.push<void>(
                MaterialPageRoute<void>(
                  builder: (_) => SettingsScreen(
                    importService: widget.importService,
                  ),
                ),
              ),
          onOpenSearch: () => _selectTab(1),
          onQuickSearch: (term) => _selectTab(1, searchSeed: term),
        );
      case 1:
        page = SearchScreen(
          key: ValueKey<String>('search_$_searchNonce'),
          seed: _searchSeed,
          onOpenVideo: _openVideo,
        );
      default:
        page = LibraryScreen(
          importService: widget.importService,
        );
    }
    return MaterialPageRoute<dynamic>(
      settings: settings,
      builder: (_) => page,
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: Scaffold(
        backgroundColor: AppColors.background,
        body: RawKeyboardListener(
          focusNode: FocusNode(),
          onKey: (event) {
            final player = widget.player;
            if (event.logicalKey == LogicalKeyboardKey.space) {
              _togglePlayPause(player);
            } else if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
              player.seekTo(player.position - const Duration(seconds: 10));
            } else if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
              final target = player.position + const Duration(seconds: 10);
              final total = player.duration;
              player.seekTo(target > total ? total : target);
            } else if (event.isMetaPressed && event.logicalKey == LogicalKeyboardKey.arrowLeft) {
              player.playPrevious();
            } else if (event.isMetaPressed && event.logicalKey == LogicalKeyboardKey.arrowRight) {
              player.skipCurrent();
            } else if (event.isMetaPressed && event.logicalKey == LogicalKeyboardKey.keyF) {
              _selectTab(1);
            } else if (event.isMetaPressed && event.logicalKey == LogicalKeyboardKey.keyL) {
              _toggleLikeCurrent(player);
            }
          },
          child: IndexedStack(
            index: _tab,
            children: [
              for (var i = 0; i < _navigatorKeys.length; i++)
                Navigator(
                  key: _navigatorKeys[i],
                  onGenerateRoute: (settings) => _tabRoute(i, settings),
                ),
            ],
          ),
        ),
        bottomNavigationBar: _bottomBar(),
      ),
    );
  }

  Future<void> _togglePlayPause(AudioPlayerService player) async {
    if (player.isPlaying) {
      await player.pause();
    } else {
      await player.resume();
    }
  }

  Future<void> _toggleLikeCurrent(AudioPlayerService player) async {
    final track = player.currentTrack;
    if (track == null) return;
    await widget.history.recordPlay(
      trackId: track.id,
      title: track.displayTitle,
      artist: track.displayArtist,
      source: track.source,
      listenPercent: 100.0,
      completedPlay: true,
      artworkUrl: track.artworkUrl,
      durationSeconds: track.duration.inSeconds,
    );
  }

  Widget _bottomBar() {
    return Consumer<AudioPlayerService>(
      builder: (context, player, _) {
        final hasTrack = player.currentTrack != null;
        return Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.transparent, AppColors.background],
              stops: [0, 0.35],
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (hasTrack)
                MiniPlayer(
                  onOpen: _openPlayer,
                  onToggle: player.togglePlayPause,
                  onNext: player.skipCurrent,
                  onPrevious: player.playPrevious,
                )
              else
                const SizedBox(height: 4),
              Theme(
                data: Theme.of(context).copyWith(
                  navigationBarTheme: NavigationBarThemeData(
                    backgroundColor: Colors.transparent,
                    surfaceTintColor: Colors.transparent,
                    indicatorColor: Colors.transparent,
                    shadowColor: Colors.transparent,
                    labelTextStyle: WidgetStateProperty.resolveWith<TextStyle>(
                      (states) => TextStyle(
                        fontFamily: AppFont.family,
                        fontSize: 10,
                        fontWeight: states.contains(WidgetState.selected)
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: states.contains(WidgetState.selected)
                            ? AppColors.text
                            : AppColors.tertiaryText,
                      ),
                    ),
                    iconTheme: WidgetStateProperty.resolveWith<IconThemeData>(
                      (states) => IconThemeData(
                        color: states.contains(WidgetState.selected)
                            ? AppColors.text
                            : AppColors.tertiaryText,
                        size: 22,
                      ),
                    ),
                  ),
                ),
                child: NavigationBar(
                  height: 62,
                  elevation: 0,
                  selectedIndex: _tab,
                  onDestinationSelected: (index) => _selectTab(index),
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
                      icon: Icon(Icons.library_music_outlined),
                      selectedIcon: Icon(Icons.library_music),
                      label: 'Your Library',
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
            ],
          ),
        );
      },
    );
  }
}
