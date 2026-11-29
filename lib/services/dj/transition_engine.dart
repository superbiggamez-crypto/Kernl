import 'dart:math' as math;

import '../../models/track.dart';

enum DjTransitionType { crossfade, quickBlend, fadeOutIn, talkOver, cut }

/// Minimal player contract so the transition engine can be tested with fakes.
abstract class TransitionPlayer {
  bool get playing;
  Duration get position;
  Future<void> prepare(Track track);
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> setVolume(double volume);
}

class _TransitionState {
  _TransitionState({
    required this.outgoing,
    required this.incoming,
    required this.type,
    required this.duration,
  });

  final int outgoing;
  final int incoming;
  final DjTransitionType type;
  final Duration duration;
  bool switchedMetadata = false;
  bool cancelled = false;
}

/// Controls two players behind one logical player API.
class TransitionEngine {
  TransitionEngine(
    this.players, {
    this.crossfadeSeconds = 6,
  });

  final List<TransitionPlayer> players;
  double crossfadeSeconds;

  Track? currentTrack;
  _TransitionState? _state;
  bool _pausedDuringTransition = false;
  bool repeatOne = false;

  bool get isTransitioning => _state != null && !_state!.cancelled;
  bool get metadataSwitched => _state?.switchedMetadata ?? false;
  int get activeIndex => _state != null && _state!.switchedMetadata
      ? _state!.incoming
      : (_state?.outgoing ?? 0);

  /// Prepares the idle player ahead of time so startup is instant.
  Future<void> preload(Track track) async {
    final idle = _state == null ? 1 : 1 - _state!.outgoing;
    await players[idle].prepare(track);
    await players[idle].setVolume(0);
  }

  Future<void> start(
    Track incoming, {
    DjTransitionType? requested,
    double? incomingGainDb,
    double? outgoingGainDb,
    bool incomingFails = false,
  }) async {
    if (incomingFails) {
      // Keep the current song; caller should try the next pick.
      return;
    }
    final outgoing = activeIndex;
    final incomingIndex = 1 - outgoing;
    if (currentTrack != null &&
        currentTrack!.duration < const Duration(seconds: 60)) {
      await _cut(outgoing, incomingIndex, incoming);
      return;
    }
    if (repeatOne) {
      await _cut(outgoing, incomingIndex, incoming);
      return;
    }

    final type = requested ?? DjTransitionType.crossfade;
    final duration = _durationFor(type);
    if (type == DjTransitionType.cut || duration <= Duration.zero) {
      await _cut(outgoing, incomingIndex, incoming);
      return;
    }

    try {
      await players[incomingIndex].prepare(incoming);
    } catch (_) {
      return;
    }
    await players[incomingIndex].seek(Duration.zero);
    await players[incomingIndex].setVolume(0);
    await players[incomingIndex].play();

    _state = _TransitionState(
      outgoing: outgoing,
      incoming: incomingIndex,
      type: type,
      duration: duration,
    );
    currentTrack = incoming;
    _pausedDuringTransition = false;
    applyProgress(0, incomingGainDb: incomingGainDb);
  }

  /// Applies a normalized transition progress in [0, 1].
  void applyProgress(double progress, {double? incomingGainDb}) {
    final state = _state;
    if (state == null || state.cancelled) return;
    final t = progress.clamp(0.0, 1.0);
    final gain = gainMultiplier(incomingGainDb);

    final volumes = DjTransitionCurve.volumes(
      type: state.type,
      progress: t,
      gainMultiplier: gain,
    );
    players[state.outgoing].setVolume(volumes.outgoing);
    players[state.incoming].setVolume(volumes.incoming);

    if (!state.switchedMetadata && t >= 0.5) {
      state.switchedMetadata = true;
    }
    if (t >= 1) {
      players[state.outgoing].pause();
      players[state.outgoing].seek(Duration.zero);
      players[state.outgoing].setVolume(0);
      players[state.incoming].setVolume(1);
      _state = null;
      _pausedDuringTransition = false;
    }
  }

  Future<void> pause() async {
    final state = _state;
    if (state == null) return;
    _pausedDuringTransition = true;
    await Future.wait([
      players[state.outgoing].pause(),
      players[state.incoming].pause(),
    ]);
  }

  Future<void> resume() async {
    final state = _state;
    if (state == null || !_pausedDuringTransition) return;
    _pausedDuringTransition = false;
    await Future.wait([
      players[state.outgoing].play(),
      players[state.incoming].play(),
    ]);
  }

  /// Seeking cancels an in-progress transition, keeping the side already past
  /// 50%; otherwise it keeps the outgoing track.
  Future<void> seek(Duration position) async {
    final state = _state;
    if (state == null) return;
    final keepIncoming = state.switchedMetadata;
    final keep = keepIncoming ? state.incoming : state.outgoing;
    final drop = keepIncoming ? state.outgoing : state.incoming;
    state.cancelled = true;
    await players[drop].pause();
    await players[drop].seek(Duration.zero);
    await players[drop].setVolume(0);
    await players[keep].setVolume(1);
    await players[keep].seek(position);
    _state = null;
  }

  Future<void> skipNow(Track next) async {
    final outgoing = activeIndex;
    await _cut(outgoing, 1 - outgoing, next);
  }

  Future<void> _cut(int outgoing, int incoming, Track track) async {
    await players[outgoing].setVolume(0.9);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    await players[outgoing].pause();
    await players[outgoing].setVolume(0);
    await players[incoming].prepare(track);
    await players[incoming].setVolume(1);
    await players[incoming].play();
    currentTrack = track;
    _state = null;
  }

  Duration _durationFor(DjTransitionType type) {
    switch (type) {
      case DjTransitionType.crossfade:
        return Duration(milliseconds: (crossfadeSeconds * 1000).round());
      case DjTransitionType.quickBlend:
        return const Duration(seconds: 2);
      case DjTransitionType.fadeOutIn:
      case DjTransitionType.talkOver:
        return const Duration(seconds: 5);
      case DjTransitionType.cut:
        return Duration.zero;
    }
  }

  /// Converts a dB offset into a linear gain, clamped to ±6 dB.
  static double gainMultiplier(double? gainDb) {
    if (gainDb == null) return 1;
    final clamped = gainDb.clamp(-6.0, 6.0);
    return math.pow(10, clamped / 20).toDouble();
  }
}

class DjVolumes {
  const DjVolumes({required this.outgoing, required this.incoming});
  final double outgoing;
  final double incoming;
}

/// Equal-power and shaped transition curves, pure so they can be unit tested.
class DjTransitionCurve {
  static DjVolumes volumes({
    required DjTransitionType type,
    required double progress,
    double gainMultiplier = 1,
  }) {
    final t = progress.clamp(0.0, 1.0);
    final angle = t * math.pi / 2;
    switch (type) {
      case DjTransitionType.quickBlend:
      case DjTransitionType.crossfade:
        return DjVolumes(
          outgoing: math.cos(angle),
          incoming: (math.sin(angle) * gainMultiplier).clamp(0.0, 1.0),
        );
      case DjTransitionType.talkOver:
        if (t < 0.6) {
          return DjVolumes(outgoing: 0.3, incoming: 0);
        }
        final local = ((t - 0.6) / 0.4).clamp(0.0, 1.0);
        final localAngle = local * math.pi / 2;
        return DjVolumes(
          outgoing: math.cos(localAngle) * 0.3,
          incoming: math.sin(localAngle) * gainMultiplier,
        );
      case DjTransitionType.fadeOutIn:
        if (t < 0.6) {
          return DjVolumes(outgoing: 1 - (t / 0.6), incoming: 0);
        }
        if (t < 0.7) return const DjVolumes(outgoing: 0, incoming: 0);
        final local = ((t - 0.7) / 0.3).clamp(0.0, 1.0);
        return DjVolumes(
          outgoing: 0,
          incoming: (local * gainMultiplier).clamp(0.0, 1.0),
        );
      case DjTransitionType.cut:
        return DjVolumes(outgoing: t < 1 ? 1 : 0, incoming: t >= 1 ? 1 : 0);
    }
  }
}
