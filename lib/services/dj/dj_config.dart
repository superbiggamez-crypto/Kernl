import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum DjTalkFrequency { rarely, sometimes, often, onlyWhenChatting }
enum DjTransitionStyle { auto, alwaysCrossfade, smoothOnly }
enum DjDiscoveryLevel { familiar, balanced, adventurous }

/// Persisted settings for the AI DJ. No API keys live here.
class DjConfig extends ChangeNotifier {
  DjConfig() {
    _modelId = defaultModelId;
  }

  static const defaultModelId = 'nvidia/nemotron-3.5-bolt-e4b';
  static const defaultSpeechRate = 0.50;
  static const defaultSpeechPitch = 1.0;
  static const _prefix = 'kernl_dj_';

  bool enabled = false;
  bool voiceEnabled = true;
  bool lockScreenCredit = false;
  bool introShown = false;
  bool respectLowPower = true;
  double speechRate = defaultSpeechRate;
  double speechPitch = defaultSpeechPitch;
  String voiceName = '';
  DjTalkFrequency talkFrequency = DjTalkFrequency.onlyWhenChatting;
  DjTransitionStyle transitionStyle = DjTransitionStyle.auto;
  DjDiscoveryLevel discoveryLevel = DjDiscoveryLevel.balanced;
  double crossfadeSeconds = 6;
  int callsPerHour = 40;
  String _modelId = defaultModelId;

  String get modelId => _modelId;
  set modelId(String value) {
    final next = value.trim();
    if (next.isEmpty || next == _modelId) return;
    _modelId = next;
    unawaited(save());
    notifyListeners();
  }

  int get talkEveryNSongs {
    switch (talkFrequency) {
      case DjTalkFrequency.rarely:
        return 6;
      case DjTalkFrequency.sometimes:
        return 4;
      case DjTalkFrequency.often:
        return 3;
      case DjTalkFrequency.onlyWhenChatting:
        return 0;
    }
  }

  double get discoveryShare {
    switch (discoveryLevel) {
      case DjDiscoveryLevel.familiar:
        return 0.1;
      case DjDiscoveryLevel.balanced:
        return 0.2;
      case DjDiscoveryLevel.adventurous:
        return 0.35;
    }
  }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    enabled = p.getBool('${_prefix}enabled') ?? false;
    voiceEnabled = p.getBool('${_prefix}voice') ?? true;
    lockScreenCredit = p.getBool('${_prefix}lock_credit') ?? false;
    introShown = p.getBool('${_prefix}intro_shown') ?? false;
    respectLowPower = p.getBool('${_prefix}respect_low_power') ?? true;
    // Migrate the old fast rate once. Existing installs stored 0.92, which is
    // almost twice AVFoundation's normal 0.5 rate.
    final rateMigrated = p.getBool('${_prefix}rate_v2') ?? false;
    final storedRate = p.getDouble('${_prefix}rate');
    speechRate = rateMigrated
        ? (storedRate ?? defaultSpeechRate).clamp(0.35, 0.8)
        : defaultSpeechRate;
    speechPitch = (p.getDouble('${_prefix}pitch') ?? defaultSpeechPitch)
        .clamp(0.9, 1.1);
    final legacyVoice = p.get('${_prefix}voice');
    voiceName = p.getString('${_prefix}voice_name') ??
        (legacyVoice is String ? legacyVoice : '');
    // Old installs auto-spoke station IDs every four songs. Default quiet.
    final talkMigrated = p.getBool('${_prefix}talk_v2') ?? false;
    talkFrequency = talkMigrated
        ? DjTalkFrequency.values[
            p.getInt('${_prefix}talk') ?? DjTalkFrequency.onlyWhenChatting.index]
        : DjTalkFrequency.onlyWhenChatting;
    transitionStyle = DjTransitionStyle.values[
        p.getInt('${_prefix}transition') ?? DjTransitionStyle.auto.index];
    discoveryLevel = DjDiscoveryLevel.values[
        p.getInt('${_prefix}discovery') ?? DjDiscoveryLevel.balanced.index];
    crossfadeSeconds = p.getDouble('${_prefix}crossfade') ?? 6;
    callsPerHour = p.getInt('${_prefix}calls_per_hour') ?? 40;
    _modelId = p.getString('${_prefix}model') ?? defaultModelId;
    notifyListeners();
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setBool('${_prefix}enabled', enabled);
    await p.setBool('${_prefix}voice', voiceEnabled);
    await p.setBool('${_prefix}lock_credit', lockScreenCredit);
    await p.setBool('${_prefix}intro_shown', introShown);
    await p.setBool('${_prefix}respect_low_power', respectLowPower);
    await p.setBool('${_prefix}rate_v2', true);
    await p.setDouble('${_prefix}rate', speechRate);
    await p.setDouble('${_prefix}pitch', speechPitch);
    await p.setString('${_prefix}voice_name', voiceName);
    await p.setBool('${_prefix}talk_v2', true);
    await p.setInt('${_prefix}talk', talkFrequency.index);
    await p.setInt('${_prefix}transition', transitionStyle.index);
    await p.setInt('${_prefix}discovery', discoveryLevel.index);
    await p.setDouble('${_prefix}crossfade', crossfadeSeconds);
    await p.setInt('${_prefix}calls_per_hour', callsPerHour);
    await p.setString('${_prefix}model', _modelId);
  }

  Future<void> update(void Function() mutate) async {
    mutate();
    await save();
    notifyListeners();
  }
}
