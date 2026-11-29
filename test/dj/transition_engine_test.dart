import 'package:flutter_test/flutter_test.dart';

import 'package:kernl/models/track.dart';
import 'package:kernl/services/dj/transition_engine.dart';

class _FakePlayer implements TransitionPlayer {
  @override
  bool playing = false;
  @override
  Duration position = Duration.zero;
  double volume = 1;
  Track? prepared;
  final List<double> volumes = [];

  @override
  Future<void> prepare(Track track) async => prepared = track;
  @override
  Future<void> play() async => playing = true;
  @override
  Future<void> pause() async => playing = false;
  @override
  Future<void> seek(Duration position) async => this.position = position;
  @override
  Future<void> setVolume(double volume) async {
    this.volume = volume;
    volumes.add(volume);
  }
}

Track _track(String id, {Duration? duration}) => Track(
      id: id,
      source: 'local',
      title: 'Track $id',
      artist: 'Artist',
      duration: duration ?? const Duration(minutes: 4),
    );

void main() {
  test('equal-power curves sum near unity through a crossfade', () {
    for (final t in [0.0, 0.25, 0.5, 0.75, 1.0]) {
      final v = DjTransitionCurve.volumes(
        type: DjTransitionType.crossfade,
        progress: t,
      );
      final energy = v.outgoing * v.outgoing + v.incoming * v.incoming;
      expect(energy, closeTo(1.0, 0.02));
    }
  });

  test('switches metadata at 50% and completes at 100%', () async {
    final a = _FakePlayer();
    final b = _FakePlayer();
    final engine = TransitionEngine([a, b], crossfadeSeconds: 6);
    engine.currentTrack = _track('a');

    await engine.start(_track('b'));
    expect(engine.isTransitioning, isTrue);
    expect(engine.metadataSwitched, isFalse);

    engine.applyProgress(0.49);
    expect(engine.metadataSwitched, isFalse);

    engine.applyProgress(0.5);
    expect(engine.metadataSwitched, isTrue);
    expect(engine.activeIndex, 1);

    engine.applyProgress(1.0);
    expect(engine.isTransitioning, isFalse);
    expect(b.volume, 1.0);
  });

  test('loudness match is clamped to ±6 dB', () {
    final high = TransitionEngine.gainMultiplier(20);
    final low = TransitionEngine.gainMultiplier(-20);
    expect(high, closeTo(TransitionEngine.gainMultiplier(6), 0.0001));
    expect(low, closeTo(TransitionEngine.gainMultiplier(-6), 0.0001));

    final boosted = DjTransitionCurve.volumes(
      type: DjTransitionType.crossfade,
      progress: 0.5,
      gainMultiplier: high,
    );
    expect(boosted.incoming, greaterThan(0.7));
    expect(boosted.incoming, lessThanOrEqualTo(1.41));
  });

  test('pause/resume and seek cancel transitions safely', () async {
    final a = _FakePlayer();
    final b = _FakePlayer();
    final engine = TransitionEngine([a, b]);
    engine.currentTrack = _track('a');

    await engine.start(_track('b'));
    await engine.pause();
    expect(a.playing, isFalse);
    expect(b.playing, isFalse);
    await engine.resume();
    expect(a.playing, isTrue);

    await engine.seek(const Duration(seconds: 10));
    expect(engine.isTransitioning, isFalse);
    expect(b.volume, 0);
    expect(a.volume, 1);
    expect(a.position, const Duration(seconds: 10));
  });

  test('repeat-one and short tracks use a cut', () async {
    final a = _FakePlayer();
    final b = _FakePlayer();
    final engine = TransitionEngine([a, b])..repeatOne = true;
    engine.currentTrack = _track('a');

    await engine.start(_track('b'));
    expect(engine.isTransitioning, isFalse);
    expect(engine.currentTrack?.id, 'b');
    expect(b.volume, 1);
  });

  test('failed incoming stream keeps current track', () async {
    final a = _FakePlayer();
    final b = _FakePlayer();
    final engine = TransitionEngine([a, b]);
    engine.currentTrack = _track('a');

    await engine.start(_track('b'), incomingFails: true);
    expect(engine.currentTrack?.id, 'a');
    expect(engine.isTransitioning, isFalse);
  });
}
