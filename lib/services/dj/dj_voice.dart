import 'dart:async';

import 'package:flutter_tts/flutter_tts.dart';

/// Replaceable DJ voice interface. A cloud TTS implementation can be added
/// later without changing the controller.
abstract class DjVoice {
  bool get isSpeaking;
  Stream<double> get progress;
  Future<void> init();
  Future<void> speak(String text);
  Future<void> stop();
  Future<void> previewVoice(String voiceName);
}

class SilentDjVoice implements DjVoice {
  final StreamController<double> _progress = StreamController<double>.broadcast();

  @override
  bool get isSpeaking => false;

  @override
  Stream<double> get progress => _progress.stream;

  @override
  Future<void> init() async {}

  @override
  Future<void> speak(String text) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> previewVoice(String voiceName) async {}

  void dispose() => _progress.close();
}

/// iOS on-device speech via flutter_tts/AVSpeechSynthesizer.
class DeviceDjVoice implements DjVoice {
  DeviceDjVoice({
    FlutterTts? tts,
    Future<void> Function(double)? duckMusic,
  })  : _tts = tts ?? FlutterTts(),
        _duckMusic = duckMusic ?? ((_) async {}) {
    _tts.setStartHandler(() => _speaking = true);
    _tts.setCompletionHandler(() {
      _speaking = false;
      _progressController.add(1);
    });
    _tts.setErrorHandler((_) {
      _speaking = false;
      _progressController.add(1);
    });
  }

  final FlutterTts _tts;
  final Future<void> Function(double) _duckMusic;
  final StreamController<double> _progressController =
      StreamController<double>.broadcast();

  bool _speaking = false;
  bool _initialized = false;
  double _rate = 0.50;
  double _pitch = 1.0;
  String? _voiceName;
  int _duckGeneration = 0;
  static const _duckDown = Duration(milliseconds: 250);
  static const _duckUp = Duration(milliseconds: 400);

  @override
  bool get isSpeaking => _speaking;

  @override
  Stream<double> get progress => _progressController.stream;

  @override
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    await _tts.setLanguage('en-US');
    await _tts.setSpeechRate(_rate);
    await _tts.setPitch(_pitch);
    await _tts.setVolume(1);
    await _tts.setSharedInstance(true);
  }

  Future<void> configure({
    required double rate,
    required double pitch,
    required String voiceName,
  }) async {
    // AVFoundation accepts 0.0-1.0; 0.5 is its normal speaking rate.
    _rate = rate.clamp(0.35, 0.8);
    _pitch = pitch.clamp(0.9, 1.1);
    _voiceName = voiceName.trim().isEmpty ? null : voiceName.trim();
    if (!_initialized) return;
    await _tts.setSpeechRate(_rate);
    await _tts.setPitch(_pitch);
    if (_voiceName != null) {
      await _tts.setVoice({'name': _voiceName!, 'locale': 'en-US'});
    }
  }

  Future<List<String>> voices() async {
    final raw = await _tts.getVoices;
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((v) => v['name']?.toString() ?? '')
        .where((name) => name.isNotEmpty)
        .toList();
  }

  /// Picks the highest-quality installed English voice, preferring
  /// Premium/Enhanced variants.
  Future<String?> bestEnglishVoice() async {
    final all = await voices();
    final english = all.where((v) => v.toLowerCase().contains('en')).toList();
    for (final keyword in ['premium', 'enhanced']) {
      for (final voice in english) {
        if (voice.toLowerCase().contains(keyword)) return voice;
      }
    }
    return english.isEmpty ? null : english.first;
  }

  @override
  Future<void> speak(String text) async {
    if (text.trim().isEmpty) return;
    await init();
    await _rampDuck(_duckDown, from: 1.0, to: 0.30);
    _speaking = true;
    final totalMs = estimateSpeechMs(text);
    final started = DateTime.now();
    _progressController.add(0);
    final timer = Timer.periodic(const Duration(milliseconds: 120), (_) {
      final elapsed = DateTime.now().difference(started).inMilliseconds;
      _progressController.add((elapsed / totalMs).clamp(0.0, 1.0));
    });
    try {
      await _tts.speak(text);
    } finally {
      timer.cancel();
      _speaking = false;
      _progressController.add(1);
      await _rampDuck(_duckUp, from: 0.30, to: 1.0);
    }
  }

  @override
  Future<void> stop() async {
    await _tts.stop();
    _speaking = false;
    _progressController.add(1);
    await _rampDuck(_duckUp, from: 0.30, to: 1.0);
  }

  /// Smoothly ramps the music volume. Newer ramps cancel older ones so a
  /// stop/start pair cannot leave the music ducked.
  Future<void> _rampDuck(
    Duration duration, {
    required double from,
    required double to,
  }) async {
    final generation = ++_duckGeneration;
    const steps = 8;
    final step = duration ~/ steps;
    for (var i = 1; i <= steps; i++) {
      if (generation != _duckGeneration) return;
      final t = i / steps;
      final eased = t * t * (3 - 2 * t);
      await _duckMusic(from + (to - from) * eased);
      if (i < steps) await Future<void>.delayed(step);
    }
  }

  @override
  Future<void> previewVoice(String voiceName) async {
    await init();
    await _tts.setVoice({'name': voiceName, 'locale': 'en-US'});
    await _tts.speak('This is the voice preview.');
  }

  int estimateSpeechMs(String text) {
    final words = text.trim().split(RegExp(r'\s+')).length;
    final wordsPerSecond = 2.1 * (_rate / 0.5);
    return ((words / wordsPerSecond) * 1000).clamp(1500, 15000).round();
  }

  void dispose() {
    _duckGeneration++;
    _progressController.close();
  }
}
