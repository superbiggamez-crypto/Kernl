import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/track.dart';

/// Immutable snapshot pushed from the audio engine to the presence bridge.
class PresenceSnapshot {
  final Track? track;
  final bool isPlaying;
  final Duration position;
  final Duration duration;

  const PresenceSnapshot({
    required this.track,
    required this.isPlaying,
    required this.position,
    required this.duration,
  });
}

/// Discord presence bridge.
///
/// Discord does not expose a public Rich Presence API to iOS apps, so Kernl
/// mirrors the same information into a Discord channel webhook: title,
/// artwork, live progress and a "made by vor" button. The first message is
/// edited on every tick instead of spamming the channel.
class DiscordPresenceService {
  static const String _webhookKey = 'discord_webhook_url';
  static const String _buttonUrlKey = 'discord_button_url';
  static const String defaultButtonUrl =
      'https://github.com/superbiggamez-crypto/Kernl';
  static const Duration _interval = Duration(seconds: 15);

  String _webhookUrl = '';
  String _buttonUrl = defaultButtonUrl;
  String? _messageId;
  Timer? _timer;
  PresenceSnapshot Function()? _snapshot;

  String get webhookUrl => _webhookUrl;
  String get buttonUrl => _buttonUrl;
  bool get isEnabled => _webhookUrl.trim().isNotEmpty;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _webhookUrl = prefs.getString(_webhookKey) ?? '';
    _buttonUrl = prefs.getString(_buttonUrlKey) ?? defaultButtonUrl;
  }

  Future<void> configure({
    required String webhookUrl,
    required String buttonUrl,
  }) async {
    _webhookUrl = webhookUrl.trim();
    final button = buttonUrl.trim();
    _buttonUrl = button.isEmpty ? defaultButtonUrl : button;
    _messageId = null;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_webhookKey, _webhookUrl);
    await prefs.setString(_buttonUrlKey, _buttonUrl);
    await push();
  }

  void bind(PresenceSnapshot Function() snapshot) => _snapshot = snapshot;

  void start() {
    if (_timer != null) return;
    _timer = Timer.periodic(_interval, (_) => unawaited(push()));
    unawaited(push());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> push() async {
    if (!isEnabled) return;
    final snapshot = _snapshot;
    if (snapshot == null) return;

    final state = snapshot();
    final track = state.track;
    if (track == null) return;

    final payload = _buildPayload(state, track);
    try {
      final uri = Uri.parse(_webhookUrl);
      http.Response response;

      if (_messageId == null) {
        response = await http
            .post(
              uri,
              headers: const {'Content-Type': 'application/json'},
              body: jsonEncode(payload),
            )
            .timeout(const Duration(seconds: 10));

        if (response.statusCode == 200 || response.statusCode == 204) {
          if (response.body.isNotEmpty) {
            try {
              final body = jsonDecode(response.body) as Map<String, dynamic>;
              final id = body['id']?.toString();
              if (id != null && id.isNotEmpty) _messageId = id;
            } catch (_) {
              // Some webhook proxies return empty/odd bodies; keep posting.
            }
          }
        }
      } else {
        response = await http
            .patch(
              Uri.parse('$_webhookUrl/messages/$_messageId'),
              headers: const {'Content-Type': 'application/json'},
              body: jsonEncode(payload),
            )
            .timeout(const Duration(seconds: 10));

        if (response.statusCode == 404) {
          _messageId = null;
          await push();
          return;
        }
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        debugPrint('[DiscordPresence] HTTP ${response.statusCode}');
      }
    } catch (e) {
      debugPrint('[DiscordPresence] update skipped: $e');
    }
  }

  /// Sends a one-off verification message. Returns null on success.
  Future<String?> test() async {
    if (!isEnabled) return 'Add a Discord webhook first';

    final payload = <String, dynamic>{
      'username': 'Kernl 2.0',
      'embeds': [
        {
          'title': 'Kernl 2.0',
          'description': 'Discord presence connected ✅',
          'color': 0x1DB954,
        },
      ],
      'components': [
        [
          {
            'type': 2,
            'style': 5,
            'label': 'made by vor',
            'url': _buttonUrl,
          },
        ],
      ],
      'allowed_mentions': {'parse': []},
    };

    try {
      final response = await http
          .post(
            Uri.parse(_webhookUrl),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode >= 200 && response.statusCode < 300) {
        return null;
      }
      return 'HTTP ${response.statusCode}';
    } catch (e) {
      return e.toString();
    }
  }

  Map<String, dynamic> _buildPayload(PresenceSnapshot state, Track track) {
    final total = state.duration.inMilliseconds;
    final ratio = total > 0
        ? (state.position.inMilliseconds / total).clamp(0.0, 1.0)
        : 0.0;
    const blocks = 18;
    final filled = (ratio * blocks).round();
    final bar =
        '${'█' * filled}${'░' * (blocks - filled)}';

    final embed = <String, dynamic>{
      'title': 'Kernl 2.0',
      'description':
          '${state.isPlaying ? '▶ Now playing' : '⏸ Paused'}\n'
          '**${track.title}**\n'
          '${track.artist}',
      'color': 0x1DB954,
      'fields': [
        {
          'name': 'Progress',
          'value': '`${_format(state.position)} / ${_format(state.duration)}`\n'
              '`$bar`',
          'inline': false,
        },
      ],
      'footer': {
        'text': 'Ad-free playback • ${track.source.toUpperCase()}',
      },
    };

    final artwork = track.artworkUrl;
    if (artwork != null && artwork.isNotEmpty) {
      embed['thumbnail'] = {'url': artwork};
    }

    return <String, dynamic>{
      'username': 'Kernl 2.0',
      'embeds': [embed],
      'components': [
        [
          {
            'type': 2,
            'style': 5,
            'label': 'made by vor',
            'url': _buttonUrl,
          },
        ],
      ],
      'allowed_mentions': {'parse': []},
    };
  }

  String _format(Duration d) {
    final hours = d.inHours;
    final minutes = d.inMinutes.remainder(60);
    final seconds = d.inSeconds.remainder(60);
    final secondsText = seconds.toString().padLeft(2, '0');
    return hours > 0
        ? '$hours:${minutes.toString().padLeft(2, '0')}:$secondsText'
        : '$minutes:$secondsText';
  }
}
