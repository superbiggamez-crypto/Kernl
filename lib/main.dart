// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:path_provider/path_provider.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'models/history_entry.dart';
import 'models/track.dart';
import 'services/audio_player_service.dart';
import 'services/dj/dj_config.dart';
import 'services/dj/dj_controller.dart';
import 'services/dj/dj_memory.dart';
import 'services/dj/dj_secret_service.dart';
import 'services/extractor_service.dart';
import 'services/instance_manager.dart';
import 'services/invidious_search_service.dart';
import 'services/stream_resolver_service.dart';
import 'services/features/features.dart';
import 'services/history_manager.dart';
import 'services/import/import_service.dart';
import 'services/media_session_service.dart';
import 'services/playlist_storage.dart';
import 'services/temp_file_manager.dart';
import 'ui/app_theme.dart';
import 'ui/artist_screen.dart';
import 'ui/home_screen.dart';
import 'ui/library_screen.dart';
import 'ui/player_screen.dart';
import 'ui/queue_screen.dart';
import 'ui/search_screen.dart';
import 'ui/settings_screen.dart';
import 'ui/video_player_screen.dart';
import 'ui/widgets/mini_player.dart';
import 'ui/widgets/features/detent_sheet.dart';
import 'ui/widgets/features/responsive_layout.dart';
import 'ui/widgets/features/status_bar_style.dart';
import 'ui/widgets/features/voiceover_actions.dart';
import 'ui/widgets/kernl_logo.dart';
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

  // Rank and persist Invidious/Piped/Cobalt mirrors before the first search
  // so the fastest mirror is used with zero extra registry latency.
  final instanceManager = MultiTierInstanceManager.instance;
  instanceManager.init();
  await instanceManager.initFromPreferences();
  final invidiousSearch = InvidiousSearchService(instanceManager);
  final streamResolver = StreamResolverService(instanceManager, extractor);
  await streamResolver.init();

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
  // Load before the player/UI exist so crossfade and voice settings apply to
  // the very first song instead of a late post-frame configuration tick.
  await djConfig.load();
  final djSecrets = DjSecretService();
  final dj = DjController(
    player: player,
    extractor: extractor,
    config: djConfig,
    secrets: djSecrets,
    memory: DjMemory(),
    duckMusic: (volume) => player.setVolume(volume),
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
        Provider<MultiTierInstanceManager>.value(value: instanceManager),
        Provider<InvidiousSearchService>.value(value: invidiousSearch),
        Provider<StreamResolverService>.value(value: streamResolver),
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
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(dj.init());
    unawaited(KernlFeatures.instance.init());
  });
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
  StreamSubscription<String>? _quickActionSub;
  StreamSubscription<String>? _spotlightSub;
  StreamSubscription<String>? _urlSub;
  Timer? _featureTimer;
  int _tab = 0;
  String _searchSeed = '';
  int _searchNonce = 0;
  KernlClipboardMatch? _clipboardMatch;
  bool _clipboardShown = false;
  String? _handoffKey;
  String? _notifiedKey;
  String? _notifiedTrackKey;

  @override
  void initState() {
    super.initState();
    _errorSubscription = widget.player.errorStream.listen(_showError);
    widget.player.addListener(_onPlayerChangedForFeatures);
    _quickActionSub =
        KernlFeatures.instance.quickActionSelected.listen(_handleQuickAction);
    _spotlightSub =
        KernlFeatures.instance.spotlightOpened.listen(_handleSpotlightOpen);
    _urlSub = widget.urlController.stream.listen(_handleIncomingUrl);
    // Attach before any playback starts; otherwise the player keeps its zero
    // crossfade default for the first song.
    context.read<DjConfig>().addListener(_onDjConfigChanged);
    _onDjConfigChanged();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      widget.tempFiles.startCleanup();
      unawaited(context.read<HistoryManager>().getHistory());
      widget.extractor.startInstanceDiscovery();
      await KernlFeatures.instance.init();
      if (!mounted) return;
      final restored = await KernlFeatures.instance.restoration.restore();
      if (!mounted) return;
      if (restored.tab >= 0 && restored.tab < _navigatorKeys.length) {
        setState(() => _tab = restored.tab);
      }
      if (restored.position > Duration.zero &&
          widget.player.currentTrack != null &&
          restored.position < widget.player.duration) {
        unawaited(widget.player.seekTo(restored.position));
      }
      try {
        const urlChannel = MethodChannel('com.kernl.url_handler');
        final initialUrl = await urlChannel.invokeMethod<String>('getInitialUrl');
        if (initialUrl != null && mounted) _handleIncomingUrl(initialUrl);
      } catch (_) {}
      unawaited(_checkClipboard());
      _featureTimer = Timer.periodic(
        const Duration(seconds: 5),
        (_) => _tickFeatures(),
      );
    });
  }

  Future<void> _checkClipboard() async {
    if (_clipboardShown) return;
    try {
      final clipboard = await Clipboard.getData('text/plain');
      final match = KernlFeatures.instance.clipboard.detect(clipboard?.text);
      if (!match.isKnown || !mounted) return;
      setState(() => _clipboardMatch = match);
      _showClipboardBanner();
    } catch (_) {}
  }

  void _showClipboardBanner() {
    final match = _clipboardMatch;
    if (match == null || _clipboardShown) return;
    _clipboardShown = true;
    final isUrl = match.isUrl;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Text(isUrl
                ? 'Open link from clipboard? '
                : 'Search clipboard text? '),
            TextButton(
              onPressed: () {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
                if (isUrl) {
                  unawaited(_navigateToImport(match.canonicalUrl!));
                } else {
                  _selectTab(1, searchSeed: match.query ?? match.raw);
                }
              },
              child: Text(isUrl ? 'Open' : 'Search'),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: () =>
                  ScaffoldMessenger.of(context).hideCurrentSnackBar(),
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

  void _handleIncomingUrl(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null || !mounted) return;
    if (uri.scheme != 'kernl' || uri.host != 'import') return;
    final encoded = uri.queryParameters['url'] ?? uri.queryParameters['u'];
    if (encoded == null || encoded.trim().isEmpty) return;
    unawaited(_navigateToImport(encoded));
  }

  Future<void> _navigateToImport(String url) async {
    setState(() => _clipboardMatch = null);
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
    _quickActionSub?.cancel();
    _spotlightSub?.cancel();
    _urlSub?.cancel();
    _featureTimer?.cancel();
    if (mounted) context.read<DjConfig>().removeListener(_onDjConfigChanged);
    widget.player.removeListener(_onPlayerChangedForFeatures);
    unawaited(widget.handler.close());
    widget.tempFiles.dispose();
    widget.extractor.dispose();
    unawaited(widget.player.dispose());
    KernlFeatures.instance.dispose();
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

  void _onDjConfigChanged() {
    final config = context.read<DjConfig>();
    widget.handler.setDjCredit(config.lockScreenCredit);
    final style = switch (config.transitionStyle) {
      DjTransitionStyle.auto => config.crossfadeSeconds > 0
          ? DjTransitionType.crossfade
          : DjTransitionType.cut,
      DjTransitionStyle.alwaysCrossfade => DjTransitionType.crossfade,
      DjTransitionStyle.smoothOnly => DjTransitionType.quickBlend,
    };
    widget.player.setCrossfade(config.crossfadeSeconds, style);
  }

  void _onPlayerChangedForFeatures() {
    final track = widget.player.currentTrack;
    if (track != null && widget.player.isPlaying) {
      final key = '${track.source}|${track.id}';
      if (key != _handoffKey) {
        _handoffKey = key;
        unawaited(
          KernlFeatures.instance.handoff.update(
            track.displayTitle,
            track.displayArtist,
          ),
        );
        unawaited(KernlFeatures.instance.spotlight.indexTrack(track));
      }
    } else if (track == null) {
      _handoffKey = null;
      unawaited(KernlFeatures.instance.handoff.invalidate());
    }
  }

  void _tickFeatures() {
    final player = widget.player;
    final track = player.currentTrack;
    final next = player.nextTrack;
    final total = player.duration;
    final trackKey = track == null ? '' : '${track.source}|${track.id}';
    if (trackKey != _notifiedTrackKey) {
      _notifiedTrackKey = trackKey;
      _notifiedKey = null;
      unawaited(KernlFeatures.instance.notifications.cancelNextTrack());
    }
    if (track != null &&
        next != null &&
        player.isPlaying &&
        total > Duration.zero) {
      final remaining = total - player.position;
      if (remaining > Duration.zero &&
          remaining <= const Duration(seconds: 30)) {
        final key = '${track.source}|${track.id}|${next.source}|${next.id}';
        if (key != _notifiedKey) {
          _notifiedKey = key;
          unawaited(
            KernlFeatures.instance.notifications.scheduleNextTrack(
              next.displayTitle,
              next.displayArtist,
              DateTime.now().add(remaining),
            ),
          );
        }
      }
    } else if (!player.isPlaying || track == null) {
      unawaited(KernlFeatures.instance.notifications.cancelNextTrack());
    }
    unawaited(
        KernlFeatures.instance.restoration.savePlayerPosition(player.position));
  }

  void _handleQuickAction(String action) {
    if (!mounted) return;
    switch (action) {
      case KernlQuickAction.playPause:
        unawaited(_togglePlayPause(widget.player));
      case KernlQuickAction.search:
        _selectTab(1);
      case KernlQuickAction.dj:
        _selectTab(0);
        unawaited(context.read<DjController>().toggle());
    }
  }

  Future<void> _handleSpotlightOpen(String identifier) async {
    if (!identifier.startsWith('track:')) return;
    final parts = identifier.split(':');
    if (parts.length < 3) return;
    final source = parts[1];
    final id = parts.sublist(2).join(':');
    final entry = widget.history.entries.firstWhere(
      (e) => e.source == source && e.id == id,
      orElse: () => widget.history.entries.first,
    );
    if (entry.source != source || entry.id != id || !mounted) return;
    await _playHistoryEntry(entry);
  }

  Future<void> _playHistoryEntry(PlayHistoryEntry entry) async {
    final player = widget.player;
    final track = Track(
      id: entry.id,
      source: entry.source,
      title: entry.title,
      artist: entry.artist,
      artworkUrl: entry.artworkUrl,
      duration: Duration(seconds: entry.durationSeconds),
    );
    await player.playNow(
      track,
      context: widget.history.entries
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
          .toList(),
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
    unawaited(KernlFeatures.instance.restoration.saveTab(index));
  }

  NavigatorState? get _activeNavigator => _navigatorKeys[_tab].currentState;

  Future<void> _showPlayerActions() async {
    final track = widget.player.currentTrack;
    if (track == null || !mounted) return;
    const actions = <String>['Open full player', 'Open queue', 'Share track'];
    final choice = await showKernlDetentSheet(
      context: context,
      title: track.displayTitle,
      message: track.displayArtist,
      actions: actions,
      detent: KernlDetent.medium,
    );
    if (choice == 'Open full player') {
      unawaited(_openPlayer());
    } else if (choice == 'Open queue') {
      unawaited(_openQueue());
    } else if (choice == 'Share track') {
      unawaited(
        KernlFeatures.instance.share.shareTrack(
          track.displayTitle,
          track.displayArtist,
        ),
      );
    }
  }

  Widget _miniPlayer(AudioPlayerService player) {
    final track = player.currentTrack;
    return KernlVoiceOverActions(
      isPlaying: player.isPlaying,
      label: track == null
          ? 'No track playing'
          : '${track.displayTitle} by ${track.displayArtist}',
      onPlayPause:
          track == null ? null : () => unawaited(player.togglePlayPause()),
      onNext: track == null ? null : () => unawaited(player.skipCurrent()),
      onOpenQueue: track == null ? null : _openQueue,
      child: MiniPlayer(
        onOpen: _openPlayer,
        onToggle: player.togglePlayPause,
        onNext: player.skipCurrent,
        onPrevious: player.playPrevious,
        onLongPress: _showPlayerActions,
      ),
    );
  }

  List<NavigationDestination> get _destinations => const [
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
      ];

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

  Future<void> _openArtist(Track track) async {
    if (track.source != 'youtube' || !mounted) return;
    final navigator = _activeNavigator;
    if (navigator == null) return;
    var channelId = track.artistId;
    if (channelId.isEmpty) {
      channelId = await context.read<ExtractorService>().resolveArtistId(
                track.displayArtist,
              ) ??
          '';
    }
    if (!mounted) return;
    if (channelId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Artist page is unavailable right now.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    await navigator.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ArtistScreen(
          channelId: channelId,
          initialName: track.displayArtist,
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
      builder: (sheetContext) => ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        child: SizedBox(
          height: MediaQuery.of(sheetContext).size.height * 0.97,
          child: KernlStatusBarStyle.light(
            child: PlayerScreen(
              onOpenQueue: () {
                Navigator.of(sheetContext).pop();
                unawaited(_openQueue());
              },
              onOpenVideo: (track) {
                Navigator.of(sheetContext).pop();
                unawaited(_openVideo(track));
              },
              onOpenArtist: (track) {
                Navigator.of(sheetContext).pop();
                unawaited(_openArtist(track));
              },
            ),
          ),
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
          onOpenArtist: _openArtist,
        );
      default:
        page = LibraryScreen(
          importService: widget.importService,
          onOpenArtist: _openArtist,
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
      home: KernlStatusBarStyle.light(
        child: KernlResponsiveShell(
          selectedIndex: _tab,
          destinations: _destinations,
          onDestinationSelected: _selectTab,
          backgroundColor: AppColors.background,
          railBackgroundColor: AppColors.surface,
          compactBottom: _bottomBar(),
          wideBottom: Consumer<AudioPlayerService>(
            builder: (context, player, _) => _miniPlayer(player),
          ),
          railLeading: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: KernlLogo(size: 24, rounded: false),
          ),
          child: RawKeyboardListener(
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
              } else if (event.isMetaPressed &&
                  event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                player.playPrevious();
              } else if (event.isMetaPressed &&
                  event.logicalKey == LogicalKeyboardKey.arrowRight) {
                player.skipCurrent();
              } else if (event.isMetaPressed &&
                  event.logicalKey == LogicalKeyboardKey.keyF) {
                _selectTab(1);
              } else if (event.isMetaPressed &&
                  event.logicalKey == LogicalKeyboardKey.keyL) {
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
        ),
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
            color: AppColors.background,
            border: Border(
              top: BorderSide(color: AppColors.divider, width: 0.5),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (hasTrack) _miniPlayer(player) else const SizedBox(height: 4),
              Theme(
                data: Theme.of(context).copyWith(
                  navigationBarTheme: NavigationBarThemeData(
                    backgroundColor: AppColors.background,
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
