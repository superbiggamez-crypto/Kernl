import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/track.dart';
import '../audio_player_service.dart';
import '../battery_monitor.dart';
import '../extractor_service.dart';
import '../reco/queue_curator.dart';
import 'ai_dj_curator.dart';
import 'dj_candidate_provider.dart';
import 'dj_config.dart';
import 'dj_context.dart';
import 'dj_memory.dart';
import 'dj_prompts.dart';
import 'dj_secret_service.dart';
import 'dj_scripts.dart';
import 'dj_voice.dart';
import 'nim_client.dart';
import 'offline_intent_parser.dart';

enum DjState { off, starting, live, thinking, speaking, offline, error }

class DjPick {
  final Track track;
  final String reason;

  const DjPick(this.track, this.reason);
}

/// State machine and scheduler for the AI DJ. Exposed through Provider.
class DjController extends ChangeNotifier {
  DjController({
    required this.player,
    required this.extractor,
    required this.config,
    required this.secrets,
    required this.memory,
    NimClient? nim,
    DjVoice? voice,
    DjScripts? scripts,
    QueueCurator? fallbackCurator,
    Future<void> Function(double)? duckMusic,
  })  : _scripts = scripts ?? DjScripts(),
        _voice = voice ?? DeviceDjVoice(duckMusic: duckMusic),
        _nim = nim ?? NimClient(secrets: secrets, config: config) {
    _curator = AiDjCurator(
      extractor: extractor,
      nim: _nim,
      config: config,
      memory: memory,
      fallback: fallbackCurator ?? RuleBasedCurator(extractor),
    );
    _candidateProvider = DjCandidateProvider(extractor, config: config);
    player.addListener(_onPlayerChanged);
    config.addListener(_onConfigChanged);
  }

  final AudioPlayerService player;
  final ExtractorService extractor;
  final DjConfig config;
  final DjSecretService secrets;
  final DjMemory memory;

  final NimClient _nim;
  final DjVoice _voice;
  final DjScripts _scripts;
  late final AiDjCurator _curator;
  late final DjCandidateProvider _candidateProvider;

  DjState _state = DjState.off;
  String _status = 'Off';
  String _caption = '';
  String _reason = '';
  double _voiceProgress = 0;
  bool _voiceMuted = false;
  int _songsSinceTalk = 0;
  int _consecutiveFailures = 0;
  DateTime? _lastAutomaticCall;
  final List<DateTime> _callTimes = [];
  final List<DateTime> _callsToday = [];
  final List<DjPick> _buffer = [];
  final List<String> _diagnostics = [];
  Track? _lastPlayerTrack;
  StreamSubscription<double>? _voiceProgressSub;
  bool _chatInFlight = false;
  Future<void>? _automaticRefillTask;

  DjState get state => _state;
  String get status => _status;
  String get caption => _caption;
  String get reason => _reason;
  double get voiceProgress => _voiceProgress;
  bool get voiceMuted => _voiceMuted;
  bool get isProcessingChat => _chatInFlight;
  bool get isOn => config.enabled && _state != DjState.off;
  bool get isLive => _state == DjState.live || _state == DjState.speaking;
  bool get introShown => config.introShown;
  List<DjPick> get picks => List.unmodifiable(_buffer);
  List<String> get diagnostics => List.unmodifiable(_diagnostics);
  List<DjMessage> get messages => memory.messages;
  List<String> get notes => memory.notes;
  String get keyStatus => secrets.keyStatus;
  bool get hasAiKey => secrets.hasKey;

  int get callsThisHour {
    final cutoff = DateTime.now().subtract(const Duration(hours: 1));
    _callTimes.removeWhere((t) => t.isBefore(cutoff));
    return _callTimes.length;
  }

  int get callsToday {
    final now = DateTime.now();
    _callsToday.removeWhere(
      (t) => t.day != now.day || t.month != now.month || t.year != now.year,
    );
    return _callsToday.length;
  }

  double get averageResponseMs {
    if (_diagnostics.isEmpty) return 0;
    final values = _diagnostics
        .where((d) => d.startsWith('CALL'))
        .map((d) =>
            int.tryParse(RegExp(r'(\d+)ms').firstMatch(d)?.group(1) ?? ''))
        .whereType<int>()
        .toList();
    if (values.isEmpty) return 0;
    return values.reduce((a, b) => a + b) / values.length;
  }

  Future<void> init() async {
    await config.load();
    _voiceMuted = !config.voiceEnabled;
    await secrets.load();
    await memory.load();
    await _nim.loadKey();
    await _voice.init();
    if (config.voiceName.isEmpty && _voice is DeviceDjVoice) {
      final best = await (_voice as DeviceDjVoice).bestEnglishVoice();
      if (best != null) await config.update(() => config.voiceName = best);
    }
    await _applyVoiceConfig();
    _voiceProgressSub = _voice.progress.listen((p) {
      _voiceProgress = p;
      notifyListeners();
    });
    if (config.enabled) {
      _setState(secrets.hasKey ? DjState.live : DjState.offline,
          secrets.hasKey ? 'Live' : 'Offline DJ');
    } else {
      _setState(DjState.off, 'Off');
    }
  }

  Future<void> toggle() async {
    if (isOn) {
      await stop();
    } else {
      await start();
    }
  }

  Future<void> start() async {
    if (isOn) return;
    await config.update(() => config.enabled = true);
    final targetState = secrets.hasKey ? DjState.live : DjState.offline;
    final targetStatus = secrets.hasKey ? 'Live' : 'Offline DJ';
    _setState(DjState.starting, 'Starting…');
    try {
      if (player.currentTrack == null) {
        // Sitting idle must not leave the orb spinning forever. _refillAutomatic
        // seeds from the queue or recent history, then always resolves state.
        await _refillAutomatic(force: true);
      } else {
        _setState(targetState, targetStatus);
      }
      if (config.voiceEnabled && player.currentTrack != null) {
        await _speak(_scripts.greeting());
      }
    } catch (error) {
      _logFailure('START', error);
      _setState(DjState.offline, 'Reconnecting…');
    } finally {
      if (isOn && (_state == DjState.starting || _state == DjState.thinking)) {
        _setState(targetState, targetStatus);
      }
      notifyListeners();
    }
  }

  Future<void> stop() async {
    await config.update(() => config.enabled = false);
    await _voice.stop();
    _buffer.clear();
    _caption = '';
    _reason = '';
    _setState(DjState.off, 'Off');
  }

  void toggleMute() {
    _voiceMuted = !_voiceMuted;
    config.update(() => config.voiceEnabled = !_voiceMuted);
    notifyListeners();
  }

  Future<List<String>> voices() => _voice is DeviceDjVoice
      ? (_voice as DeviceDjVoice).voices()
      : Future.value([]);

  Future<void> applySettings() => _applyVoiceConfig();

  Future<void> setCustomKey(String value) async {
    await secrets.setCustomKey(value);
    await _nim.loadKey();
    notifyListeners();
  }

  Future<void> clearCustomKey() async {
    await secrets.clearCustomKey();
    await _nim.loadKey();
    notifyListeners();
  }

  Future<void> sendChat(String raw) async {
    final text = raw.trim();
    if (text.isEmpty || _chatInFlight) return;
    _chatInFlight = true;
    notifyListeners();
    try {
      final refill = _automaticRefillTask;
      if (refill != null) await refill;
      await _sendChatMessage(text);
    } catch (error) {
      _logFailure('CHAT', error);
      memory
          .addAssistantMessage('I couldn’t reach the DJ just now. Try again.');
      _setState(DjState.offline, 'Offline DJ');
      try {
        await memory.save();
      } catch (saveError) {
        _logFailure('CHAT_SAVE', saveError);
      }
    } finally {
      _chatInFlight = false;
      notifyListeners();
      if (isOn && _buffer.length < 3) {
        unawaited(_refillAutomatic());
      }
    }
  }

  Future<void> _sendChatMessage(String text) async {
    memory.addUserMessage(text);
    notifyListeners();

    final intent = const OfflineIntentParser().parse(text);
    if (intent.intent == OfflineDjIntent.blockArtist ||
        intent.intent == OfflineDjIntent.skip) {
      await _handleOfflineIntent(text);
      return;
    }

    if (!secrets.hasKey) {
      await _handleOfflineIntent(text);
      return;
    }

    final ctx = await _buildContext(userMessage: text);
    _recordCall();
    final stopwatch = Stopwatch()..start();
    _setState(DjState.thinking, 'Thinking…');
    final segment = await _curator.nextSegment(ctx);
    stopwatch.stop();
    _logCall(stopwatch.elapsedMilliseconds, segment?.metadata ?? const {});

    final skipRequested = segment?.metadata['skip'] == true;
    var skipFailed = false;
    if (skipRequested) {
      try {
        await player.skipCurrent();
      } catch (error) {
        skipFailed = true;
        _logFailure('CHAT_SKIP', error);
      }
    }

    if (segment == null) {
      await _speak(_scripts.fallback());
      _setState(DjState.offline, 'Reconnecting…');
      await memory.save();
      return;
    }

    if (segment.tracks.isEmpty && !skipRequested) {
      final response = AiDjCurator.cleanText(
        segment.metadata['reply']?.toString() ?? segment.introText ?? '',
      );
      if (response.isEmpty) {
        await _speak(_scripts.fallback());
        _setState(DjState.offline, 'Reconnecting…');
      } else {
        memory.addAssistantMessage(response);
        if (config.voiceEnabled) await _speak(response, shortOnly: true);
        _setState(DjState.live, 'Live');
      }
      await memory.save();
      return;
    }

    if (segment.tracks.isNotEmpty) {
      await _applySegment(segment, announce: true);
    }
    final reply = segment.metadata['reply']?.toString();
    final answer = AiDjCurator.cleanText(
      reply ??
          (skipFailed
              ? 'I couldn’t skip that track just now.'
              : skipRequested
                  ? _scripts.gotIt()
                  : segment.introText ?? _scripts.gotIt()),
    );
    memory.addAssistantMessage(answer);
    if (config.voiceEnabled) await _speak(answer, shortOnly: true);
    await memory.save();
    _setState(DjState.live, 'Live');
  }

  Future<void> _handleOfflineIntent(String text) async {
    final trimmed = text.trim();
    final lower = trimmed.toLowerCase();
    String answer;

    final remember = RegExp(
      r'^(?:remember|note|keep in mind)\s+(.+)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (remember != null) {
      final note = remember.group(1)?.trim() ?? '';
      if (note.isEmpty) {
        answer = _scripts.fallback();
      } else {
        memory.addNote(note);
        await memory.save();
        answer = 'Got it. I’ll remember: $note';
      }
    } else if ((lower.contains('who') &&
            (lower.contains('this') || lower.contains('playing'))) ||
        lower.startsWith('what song')) {
      final current = player.currentTrack;
      answer = current == null
          ? 'Nothing is playing right now.'
          : _scripts.playingNow(current.displayTitle, current.displayArtist);
    } else {
      final intent = const OfflineIntentParser().parse(text);
      switch (intent.intent) {
        case OfflineDjIntent.play:
          final results = await extractor.search(intent.query);
          if (results.isNotEmpty) {
            player.queueNext(results.first);
            answer = _scripts.queued(results.first.displayTitle);
          } else {
            answer = _scripts.noMatch(intent.query);
          }
        case OfflineDjIntent.skip:
          await player.skipCurrent();
          answer = _scripts.gotIt();
        case OfflineDjIntent.moreLikeThis:
          final current = player.currentTrack;
          final query = current == null
              ? 'similar songs'
              : '${current.displayArtist} ${current.displayTitle} similar';
          final added = await _queueOfflineMatches(query);
          answer = added > 0
              ? '${_scripts.moreLikeThis()} I added $added track${added == 1 ? '' : 's'}.'
              : _scripts.moreLikeThis();
        case OfflineDjIntent.chill:
          final added =
              await _queueOfflineMatches('chill study ambient mellow');
          answer = added > 0
              ? '${_scripts.chill()} I added $added chilled track${added == 1 ? '' : 's'}.'
              : _scripts.chill();
        case OfflineDjIntent.hype:
          final added = await _queueOfflineMatches('high energy workout hype');
          answer = added > 0
              ? '${_scripts.hype()} I added $added high-energy track${added == 1 ? '' : 's'}.'
              : _scripts.hype();
        case OfflineDjIntent.throwbacks:
          final added =
              await _queueOfflineMatches('classic throwback 2000s hits');
          answer = added > 0
              ? '${_scripts.throwbacks()} I added $added classic${added == 1 ? '' : 's'}.'
              : _scripts.throwbacks();
        case OfflineDjIntent.surprise:
          final added =
              await _queueOfflineMatches('indie discovery hidden gems');
          answer = added > 0
              ? '${_scripts.surprise()} I added $added surprise${added == 1 ? '' : 's'}.'
              : _scripts.surprise();
        case OfflineDjIntent.blockArtist:
          final artist = intent.query.isNotEmpty
              ? intent.query
              : player.currentTrack?.displayArtist ?? '';
          if (artist.trim().isEmpty) {
            answer = 'Tell me which artist you want me to skip.';
          } else {
            memory.setPreference('no_artist', artist);
            final lowerArtist = artist.toLowerCase();
            for (final queued in List<Track>.from(player.queue)) {
              if (queued.displayArtist.toLowerCase().contains(lowerArtist)) {
                player.removeFromQueue(queued);
              }
            }
            await memory.save();
            answer = _scripts.skipArtist(artist);
          }
        case OfflineDjIntent.unknown:
          answer = _scripts.fallback();
      }
    }

    final clean = AiDjCurator.cleanText(answer);
    memory.addAssistantMessage(clean);
    if (config.voiceEnabled) await _speak(clean, shortOnly: true);
    await memory.save();
    final targetState = secrets.hasKey ? DjState.live : DjState.offline;
    _setState(targetState, secrets.hasKey ? 'Live' : 'Offline DJ');
  }

  /// Queues up to [limit] locally searched matches, respecting the session's
  /// blocked artist and the last-50 repeat guard. Returns the number queued.
  Future<int> _queueOfflineMatches(String query, {int limit = 3}) async {
    final results = await extractor.search(query);
    final blocked = memory.sessionPreferences['no_artist']?.toLowerCase();
    final recent = _recentKeys();
    var added = 0;
    for (final track in results) {
      if (added >= limit) break;
      if (recent.contains('${track.source}|${track.id}')) continue;
      if (blocked != null &&
          blocked.isNotEmpty &&
          track.displayArtist.toLowerCase().contains(blocked)) {
        continue;
      }
      player.queueNext(track);
      added++;
    }
    return added;
  }

  /// Keys for the last 50 plays, used by both online and offline curation.
  List<String> _recentKeys() => player.history.entries
      .take(50)
      .map((e) => '${e.source}|${e.id}')
      .toList();

  /// Best available curation seed. The DJ can start before anything plays by
  /// falling back to the queue and then to the most recent track.
  Track? _seedTrack() {
    final current = player.currentTrack;
    if (current != null) return current;
    if (player.queue.isNotEmpty) return player.queue.first;
    final entries = player.history.entries;
    if (entries.isEmpty) return null;
    final recent = entries.first;
    return Track(
      id: recent.id,
      source: recent.source,
      title: recent.title,
      artist: recent.artist,
      duration: Duration(seconds: recent.durationSeconds),
    );
  }

  void _logFailure(String tag, Object error) {
    final safe = DjSecretService.redact(error.toString());
    _diagnostics.add('$tag ${DateTime.now().toIso8601String()} $safe');
    if (_diagnostics.length > 100) _diagnostics.removeAt(0);
  }

  Future<void> _refillAutomatic({bool force = false}) async {
    if (_chatInFlight) return;
    final activeRefill = _automaticRefillTask;
    if (activeRefill != null) {
      await activeRefill;
      return;
    }
    if (!force) {
      if (!isOn) return;
      if (_lastAutomaticCall != null &&
          DateTime.now().difference(_lastAutomaticCall!) <
              const Duration(seconds: 45)) {
        return;
      }
      if (callsThisHour >= config.callsPerHour) return;
    }
    if (_buffer.length >= 3) return;

    _lastAutomaticCall = DateTime.now();
    _recordCall();
    final task = _performAutomaticRefill();
    _automaticRefillTask = task;
    try {
      await task;
    } finally {
      if (identical(_automaticRefillTask, task)) {
        _automaticRefillTask = null;
      }
    }
  }

  Future<void> _performAutomaticRefill() async {
    _setState(DjState.thinking, 'Picking your next songs…');
    try {
      final seed = _seedTrack();
      if (seed == null) return;

      final ctx = await _buildContext();
      final stopwatch = Stopwatch()..start();
      final segment = await _curator.nextSegment(ctx);
      stopwatch.stop();
      _logCall(stopwatch.elapsedMilliseconds, segment?.metadata ?? const {});

      if (segment == null || segment.tracks.isEmpty) {
        _consecutiveFailures++;
        if (_consecutiveFailures >= 2) {
          _setState(DjState.offline, 'Reconnecting…');
        }
        return;
      }
      _consecutiveFailures = 0;
      await _applySegment(segment);
      _setState(secrets.hasKey ? DjState.live : DjState.offline,
          secrets.hasKey ? 'Live' : 'Offline DJ');
    } catch (error) {
      _consecutiveFailures++;
      _logFailure('REFILL', error);
      if (_consecutiveFailures >= 2) {
        _setState(DjState.offline, 'Reconnecting…');
      }
    } finally {
      // Never strand the UI in "Starting…" or "Picking…" when there is no seed,
      // no network, or the model fails.
      if (isOn && (_state == DjState.starting || _state == DjState.thinking)) {
        _setState(secrets.hasKey ? DjState.live : DjState.offline,
            secrets.hasKey ? 'Live' : 'Offline DJ');
      }
    }
  }

  Future<void> _prefetch(Track track) async {
    try {
      await extractor.resolveStreamUrl(track);
    } catch (_) {
      // Prefetch is best-effort; playback resolves again when needed.
    }
  }

  /// The model may name a transition in its tool call. Apply it as a one-shot
  /// override for the next change, while keeping the user's settings as the
  /// default for everything else.
  void _applyRequestedTransition(CuratedSegment segment) {
    final raw = segment.metadata['transitions'];
    if (raw is! List || raw.isEmpty) return;
    var type = switch (raw.first.toString()) {
      'crossfade' => DjTransitionType.crossfade,
      'quick_blend' => DjTransitionType.quickBlend,
      'fade_out_in' => DjTransitionType.fadeOutIn,
      'talk_over' => DjTransitionType.talkOver,
      'cut' => DjTransitionType.cut,
      _ => null,
    };
    if (type == null) return;
    if (config.transitionStyle == DjTransitionStyle.smoothOnly &&
        type == DjTransitionType.crossfade) {
      type = DjTransitionType.quickBlend;
    }
    player.requestDjTransition(
      type,
      seconds:
          type == DjTransitionType.crossfade ? config.crossfadeSeconds : null,
    );
  }

  Future<void> _applySegment(CuratedSegment segment,
      {bool announce = false}) async {
    _applyRequestedTransition(segment);
    for (final track in segment.tracks.reversed) {
      player.queueNext(track);
      _buffer.insert(
        0,
        DjPick(
          track,
          segment.reasons[track.id] ?? segment.introText ?? 'DJ pick',
        ),
      );
      unawaited(_prefetch(track));
    }
    if (segment.tracks.isNotEmpty) {
      _reason =
          'DJ pick · ${segment.reasons[segment.tracks.first.id] ?? (segment.introText ?? 'based on your taste')}';
    }
    if (announce && segment.tracks.isNotEmpty && config.voiceEnabled) {
      final first = segment.tracks.first;
      await _speak(_scripts.upNext(first.displayTitle, first.displayArtist));
    }
    notifyListeners();
  }

  Future<void> _speak(String text, {bool shortOnly = false}) async {
    final clean = AiDjCurator.cleanText(text);
    if (clean.isEmpty) return;
    if (shortOnly && clean.split(' ').length > 30) return;
    _caption = clean;
    _setState(DjState.speaking, 'Live');
    notifyListeners();
    final lowPower =
        config.respectLowPower && BatteryMonitor.instance.isLowPowerMode;
    if (config.voiceEnabled && !_voiceMuted && !lowPower) {
      await _voice.speak(clean);
    } else {
      await Future<void>.delayed(Duration(seconds: 2));
    }
    _caption = '';
    if (isOn) _setState(DjState.live, 'Live');
  }

  Future<DjCurationContext> _buildContext({String? userMessage}) async {
    final seed = _seedTrack() ??
        Track(
          id: 'discovery',
          source: 'local',
          title: 'Discover',
          artist: 'chill indie electronic',
          duration: Duration.zero,
        );
    final candidates = await _candidateProvider.candidatesFor(seed);
    final recent = player.history.entries.take(15).toList();
    final recentIds = _recentKeys();
    return DjCurationContext(
      currentTrack: seed,
      queue: player.queue,
      recentHistory: recent
          .map(
            (e) => Track(
              id: e.id,
              source: e.source,
              title: e.title,
              artist: e.artist,
              duration: Duration(seconds: e.durationSeconds),
            ),
          )
          .toList(),
      now: DateTime.now(),
      timeOfDay: DateTime.now().hour,
      weekday: DateTime.now().weekday - 1,
      userMessage: userMessage,
      candidates: candidates,
      recentIds: recentIds,
      notes: memory.notes,
      sessionVibe: memory.sessionPreferences,
      memorySummary: memory.summary,
    );
  }

  void _onPlayerChanged() {
    final track = player.currentTrack;
    if (track != null && track != _lastPlayerTrack) {
      _lastPlayerTrack = track;
      if (isOn && _buffer.isNotEmpty && _buffer.first.track == track) {
        _buffer.removeAt(0);
      }
      _songsSinceTalk++;
      final every = config.talkEveryNSongs;
      if (isOn && every > 0 && _songsSinceTalk >= every) {
        _songsSinceTalk = 0;
        unawaited(_speak(_scripts.stationId()));
      }
      unawaited(_refillAutomatic());
    }
  }

  void _onConfigChanged() {
    unawaited(_applyVoiceConfig());
  }

  Future<void> _applyVoiceConfig() async {
    if (_voice is DeviceDjVoice) {
      await (_voice as DeviceDjVoice).configure(
        rate: config.speechRate,
        pitch: config.speechPitch,
        voiceName: config.voiceName,
      );
    }
  }

  void _recordCall() {
    final now = DateTime.now();
    _callTimes.add(now);
    _callsToday.add(now);
  }

  Future<String> testConnection() async {
    if (!secrets.hasKey) return 'No key';
    final turn = await _nim.sendTurn(
      messages: [
        {'role': 'system', 'content': djSystemPrompt},
        {'role': 'user', 'content': 'Reply with the word OK.'},
      ],
      forcedToolNames: const ['reply'],
    );
    return turn == null ? 'Failed' : 'Connected';
  }

  void _logCall(int latencyMs, Map<String, dynamic> metadata) {
    final tools = (metadata['usage'] ?? const {}) is Map
        ? (metadata['usage'] as Map).keys.join(',')
        : '';
    _diagnostics.add(
      'CALL ${DateTime.now().toIso8601String()} ${latencyMs}ms tools=[$tools] '
      'fallback=${metadata['usedFallback'] ?? false} '
      'picks=${metadata['accepted'] ?? 0}',
    );
    if (_diagnostics.length > 100) _diagnostics.removeAt(0);
  }

  void markIntroShown() {
    if (config.introShown) return;
    unawaited(config.update(() => config.introShown = true));
    notifyListeners();
  }

  void removePickAt(int index) {
    if (index < 0 || index >= _buffer.length) return;
    final pick = _buffer.removeAt(index);
    player.removeFromQueue(pick.track);
    notifyListeners();
  }

  void reorderPick(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _buffer.length) return;
    var target = newIndex;
    if (target > oldIndex) target--;
    if (target < 0 || target >= _buffer.length || target == oldIndex) return;
    final pick = _buffer.removeAt(oldIndex);
    _buffer.insert(target, pick);
    player.clearQueue();
    for (final queued in _buffer) {
      player.enqueue(queued.track);
    }
    notifyListeners();
  }

  Future<void> playPickNow(int index) async {
    if (index < 0 || index >= _buffer.length) return;
    final pick = _buffer.removeAt(index);
    await player.playNow(pick.track,
        context: _buffer.map((p) => p.track).toList());
    notifyListeners();
  }

  Future<void> clearChatAndMemory() async {
    memory.clearAll();
    await memory.save();
    notifyListeners();
  }

  Future<void> addNote(String note) async {
    memory.addNote(note);
    await memory.save();
    notifyListeners();
  }

  Future<void> deleteNote(String note) async {
    memory.removeNote(note);
    await memory.save();
    notifyListeners();
  }

  void _setState(DjState state, String status) {
    _state = state;
    _status = status;
    notifyListeners();
  }

  @override
  void dispose() {
    player.removeListener(_onPlayerChanged);
    config.removeListener(_onConfigChanged);
    _voiceProgressSub?.cancel();
    if (_voice is SilentDjVoice) (_voice as SilentDjVoice).dispose();
    if (_voice is DeviceDjVoice) (_voice as DeviceDjVoice).dispose();
    super.dispose();
  }
}
