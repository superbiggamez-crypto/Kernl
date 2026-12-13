// Copyright (c) 2024. Based on yt-dlp and Levyra's zemer-cipher.
// Port of YouTube signature/n-parameter deciphering logic to Dart.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:flutter/foundation.dart';

import 'extractor_service.dart';

/// Main service for YouTube stream URL extraction with full signature/n-parameter deciphering.
class YouTubeStreamExtractor {
  YouTubeStreamExtractor({
    http.Client? client,
    Duration? timeout,
  })  : _client = client ?? http.Client(),
        _timeout = timeout ?? const Duration(seconds: 15);

  final http.Client _client;
  final Duration _timeout;

  // Cache for player JS and transform functions
  final Map<String, _PlayerJsTransform> _transformCache = {};

  // YouTube InnerTube API constants
  static const String _apiKey = 'AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8';
  static const String _baseUrl = 'https://music.youtube.com/youtubei/v1';
  static const String _clientName = 'WEB_REMIX';
  static const String _clientVersion = '1.20251020.01.00';

  static const String _embedUrl = 'https://www.youtube.com/embed/';
  static const String _watchUrl = 'https://www.youtube.com/watch?v=';

  // YouTube stream host patterns
  static const String _googlevideoHost = 'googlevideo.com';
  static const String _ytPrefix = 'yt';

  /// Extract a playable stream URL for a YouTube video ID.
  ///
  /// This is the main entry point - it handles:
  /// 1. InnerTube player request to get stream formats
  /// 2. Signature cipher (s parameter) deciphering
  /// 3. n-parameter transformation using player JS
  /// 4. Returns the best quality stream URL
  Future<String?> extractStreamUrl(String videoId, {AudioQuality quality = AudioQuality.high}) async {
    try {
      debugPrint('[YouTubeStreamExtractor] Extracting stream for $videoId');

      // 1. Get player response with stream formats
      final playerResponse = await _getPlayerResponse(videoId);
      if (playerResponse == null) return null;

      // 2. Extract and rank formats
      final formats = _extractFormats(playerResponse);
      if (formats.isEmpty) return null;

      // 3. Filter by quality preference
      final qualityFormats = _filterByQuality(formats, quality);
      if (qualityFormats.isEmpty) return null;

      // 4. Try each format in order until one works
      for (final format in qualityFormats) {
        final url = await _resolveFormatUrl(format, videoId);
        if (url != null) {
          debugPrint('[YouTubeStreamExtractor] Resolved URL for itag ${format.itag}');
          return url;
        }
      }

      return null;
    } catch (e, st) {
      debugPrint('[YouTubeStreamExtractor] Error: $e\n$st');
      return null;
    }
  }

  /// Get player response from InnerTube API
  Future<Map<String, dynamic>?> _getPlayerResponse(String videoId) async {
    final body = {
      'context': _buildContext(),
      'videoId': videoId,
      'playbackContext': {
        'contentPlaybackContext': {
          'html5Preference': 'HTML5_PREF_WANTS',
          'signatureTimestamp': (DateTime.now().millisecondsSinceEpoch / 1000).round().toString(),
        },
      },
      'params': 'gAAA',
    };

    final uri = Uri.parse('$_baseUrl/player?key=$_apiKey');
    final response = await _client
        .post(uri, headers: _buildHeaders(), body: jsonEncode(body))
        .timeout(_timeout);

    if (response.statusCode != 200) return null;
    return jsonDecode(response.body) as Map<String, dynamic>?;
  }

  /// Extract audio formats from player response
  List<_StreamFormat> _extractFormats(Map<String, dynamic> playerResponse) {
    final streamingData = playerResponse['streamingData'] as Map<String, dynamic>?;
    if (streamingData == null) return [];

    final formats = <_StreamFormat>[];
    
    // Add adaptive formats (audio only)
    final adaptiveFormats = streamingData['adaptiveFormats'] as List<dynamic>?;
    if (adaptiveFormats != null) {
      formats.addAll(adaptiveFormats
          .whereType<Map<String, dynamic>>()
          .where((f) => (f['mimeType'] as String? ?? '').startsWith('audio/'))
          .map(_StreamFormat.fromJson));
    }

    // Add regular formats as fallback
    final regularFormats = streamingData['formats'] as List<dynamic>?;
    if (regularFormats != null) {
      formats.addAll(regularFormats
          .whereType<Map<String, dynamic>>()
          .where((f) => (f['mimeType'] as String? ?? '').startsWith('audio/'))
          .map(_StreamFormat.fromJson));
    }

    // Sort by preference: Opus > AAC, then by bitrate
    formats.sort((a, b) {
      final aRank = _formatRank(a.itag);
      final bRank = _formatRank(b.itag);
      if (aRank != bRank) return bRank.compareTo(aRank);
      return b.bitrate.compareTo(a.bitrate);
    });

    return formats;
  }

  /// Filter formats by quality preference
  List<_StreamFormat> _filterByQuality(List<_StreamFormat> formats, AudioQuality quality) {
    switch (quality) {
      case AudioQuality.auto:
      case AudioQuality.high:
        return formats;
      case AudioQuality.lossless:
        // Prefer FLAC lossless itags
        return formats.where((f) => f.itag == 337 || f.itag == 338).toList();
      case AudioQuality.high320:
        // Prefer 320kbps itags
        return formats.where((f) => f.itag == 325 || f.itag == 328 || f.bitrate >= 256000).toList();
      case AudioQuality.high:
        return formats;
      case AudioQuality.medium:
        return formats.where((f) => f.bitrate <= 160000).toList();
      case AudioQuality.low:
        return formats.where((f) => f.bitrate <= 80000).toList();
      case AudioQuality.dataSaver:
        return formats.where((f) => f.itag == 249).toList();
    }
    return formats;
  }

  /// Resolve a format to a playable URL
  Future<String?> _resolveFormatUrl(_StreamFormat format, String videoId) async {
    // Direct URL (no signature)
    if (format.url != null && format.url!.isNotEmpty) {
      return format.url;
    }

    // Signature cipher (s parameter)
    if (format.signatureCipher != null && format.signatureCipher!.isNotEmpty) {
      final url = _resolveSignatureCipher(format.signatureCipher!);
      if (url != null) return url;
    }

    // n-parameter (requires player JS transformation)
    if (format.n != null && format.n!.isNotEmpty) {
      final url = await _resolveNParameter(format, videoId);
      if (url != null) return url;
    }

    return null;
  }

  /// Resolve signature cipher (s parameter)
  String? _resolveSignatureCipher(String cipher) {
    try {
      final params = Uri.splitQueryString(cipher);
      final url = params['url'];
      final s = params['s'] ?? params['sig'];
      
      if (url != null && s != null) {
        return '$url&sig=$s';
      }
      return null;
    } catch (e) {
      debugPrint('[YouTubeStreamExtractor] Cipher resolve failed: $e');
      return null;
    }
  }

  /// Resolve n-parameter using player JS transformation
  Future<String?> _resolveNParameter(_StreamFormat format, String videoId) async {
    try {
      // Get transform function for this video
      final transform = await _getPlayerTransform(videoId);
      if (transform == null) return null;

      // Get base URL from signature cipher
      final cipher = format.signatureCipher;
      if (cipher == null) return null;

      final params = Uri.splitQueryString(cipher);
      final baseUrl = params['url'];
      if (baseUrl == null) return null;

      // Apply transform to n parameter
      final signature = transform.apply(format.n!);
      if (signature == null) return null;

      return '$baseUrl&sig=$signature';
    } catch (e) {
      debugPrint('[YouTubeStreamExtractor] n-parameter resolve failed: $e');
      return null;
    }
  }

  /// Get or create player JS transform for a video
  Future<_PlayerJsTransform?> _getPlayerTransform(String videoId) async {
    // Check cache
    final cacheKey = videoId.substring(0, min(11, videoId.length));
    if (_transformCache.containsKey(cacheKey)) {
      final cached = _transformCache[cacheKey]!;
      if (!cached.isExpired) return cached;
    }

    // Extract player JS URL from embed page
    final jsUrl = await _extractPlayerJsUrl();
    if (jsUrl == null) return null;

    // Fetch and parse player JS
    final response = await _client.get(Uri.parse(jsUrl)).timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) return null;

    final transform = _parsePlayerJs(response.body);
    if (transform != null) {
      _transformCache[cacheKey] = transform;
    }
    return transform;
  }

  /// Extract player JS URL from YouTube embed page
  Future<String?> _extractPlayerJsUrl() async {
    try {
      final response = await _client
          .get(Uri.parse('$_embedUrl/video_id'))
          .timeout(const Duration(seconds: 15));
      
      if (response.statusCode != 200) return null;

      // Pattern: /s/player/.../player_ias.vflset/.../base.js
      final regex = RegExp(r'"/s/player/[^"]+/base\.js"');
      final match = regex.firstMatch(response.body);
      if (match != null) {
        final jsPath = match.group(0)!.replaceAll('"', '');
        return 'https://www.youtube.com$jsPath';
      }

      // Fallback: look for ytcfg.set with PLAYER_JS_URL
      final ytcfgRegex = RegExp(r'ytcfg\.set\(({.+?})\);', dotAll: true);
      final ytcfgMatch = ytcfgRegex.firstMatch(response.body);
      if (ytcfgMatch != null) {
        // Parse the config JSON
        try {
          final configStr = ytcfgMatch.group(1)!;
          final config = jsonDecode(configStr) as Map<String, dynamic>;
          final jsUrl = config['PLAYER_JS_URL'] as String?;
          if (jsUrl != null && jsUrl.isNotEmpty) {
            return 'https://www.youtube.com$jsUrl';
          }
        } catch (_) {}
      }

      return null;
    } catch (e) {
      debugPrint('[YouTubeStreamExtractor] JS URL extract failed: $e');
      return null;
    }
  }

  /// Parse player JS to extract transform functions
  _PlayerJsTransform? _parsePlayerJs(String jsContent) {
    try {
      // Find the transform function - it's typically called with the n parameter
      // Pattern: function name(a){...} or var name=function(a){...}
      
      // First, find the function that does the transformation
      // It typically has: a.split("") or similar operations
      final splitRegex = RegExp(r'(\w+)\.split\(""\)');
      final splitMatch = splitRegex.firstMatch(jsContent);
      if (splitMatch == null) return null;

      final varName = splitMatch.group(1);
      if (varName == null) return null;

      // Find the function that operates on this variable
      // Pattern: function $name($var){...} or var $name=function($var){...}
      final funcRegex = RegExp(
        r'(?:function\s+(\w{1,2})\s*\(\s*' + varName + r'\s*\)|' +
        r'var\s+(\w{1,2})\s*=\s*function\s*\(\s*' + varName + r'\s*\))' +
        r'\s*\{([\s\S]*?)\n\s*\}',
      );
      final funcMatch = funcRegex.firstMatch(jsContent);
      if (funcMatch == null) return null;

      final funcName = funcMatch.group(1) ?? funcMatch.group(2);
      final funcBody = funcMatch.group(3);
      if (funcName == null || funcBody == null) return null;

      // Parse operations in the function body
      final operations = _parseTransformOperations(funcBody, varName);
      if (operations.isEmpty) return null;

      debugPrint('[YouTubeStreamExtractor] Parsed ${operations.length} operations for transform');
      return _PlayerJsTransform(operations);
    } catch (e) {
      debugPrint('[YouTubeStreamExtractor] JS parse failed: $e');
      return null;
    }
  }

  /// Parse transform operations from JS function body
  List<_TransformOp> _parseTransformOperations(String funcBody, String varName) {
    final operations = <_TransformOp>[];
    
    // Pattern: varName.method(args) or varName = varName.method(args)
    final methodRegex = RegExp(
      varName + r'\s*(?:=\s*)?' + varName + r'\.(\w+)\(([^)]*)\)',
    );

    for (final match in methodRegex.allMatches(funcBody)) {
      final method = match.group(1);
      if (method == null) continue;
      final argsStr = match.group(2) ?? '';
      final args = argsStr.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
      
      operations.add(_TransformOp(method, args));
    }

    return operations;
  }

  // Build InnerTube context
  Map<String, dynamic> _buildContext() => {
    'client': {
      'clientName': _clientName,
      'clientVersion': _clientVersion,
      'hl': 'en',
      'gl': 'US',
      'utcOffsetMinutes': 0,
      'deviceMake': 'Google',
      'deviceModel': 'Pixel 7',
      'userAgent': 'Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36',
      'clientFormFactor': 'UNKNOWN_FORM_FACTOR',
    },
    'user': {'lockedSafetyMode': false},
    'request': {'useSsl': true, 'internalExperimentFlags': []},
  };

  Map<String, String> _buildHeaders() => {
    'Content-Type': 'application/json',
    'User-Agent': 'Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36',
    'Origin': 'https://music.youtube.com',
    'Referer': 'https://music.youtube.com/',
    'X-Goog-Api-Key': _apiKey,
    'X-YouTube-Client-Name': '67',
    'X-YouTube-Client-Version': _clientVersion,
    'X-Forwarded-For': _randomIp(),
    'X-Real-IP': _randomIp(),
  };

  String _randomIp() {
    final random = Random.secure();
    return List.generate(4, (_) => random.nextInt(256)).join('.');
  }

  int _formatRank(int itag) {
    const ranks = {
      // Lossless (rare, from YouTube Music)
      338: 200, // FLAC lossless (rare)
      337: 200, // FLAC lossless
      // High quality
      251: 100, // Opus ~160kbps
      250: 90,  // Opus ~70kbps
      249: 80,  // Opus ~50kbps
      140: 70,  // AAC ~128kbps
      256: 60,  // AAC ~192kbps
      258: 50,  // AAC ~384kbps
      // 320kbps (from YouTube Music premium)
      325: 95,  // Opus ~320kbps (rare)
      328: 95,  // AAC ~320kbps (rare)
    };
    return ranks[itag] ?? 0;
  }

  void dispose() {
    _client.close();
    _transformCache.clear();
  }
}

/// Stream format from YouTube
class _StreamFormat {
  final int itag;
  final String? url;
  final String? signatureCipher;
  final String? n;
  final int bitrate;
  final String mimeType;

  _StreamFormat({
    required this.itag,
    this.url,
    this.signatureCipher,
    this.n,
    required this.bitrate,
    required this.mimeType,
  });

  factory _StreamFormat.fromJson(Map<String, dynamic> json) {
    return _StreamFormat(
      itag: (json['itag'] as num).toInt(),
      url: json['url'] as String?,
      signatureCipher: json['signatureCipher'] as String?,
      n: json['n'] as String?,
      bitrate: (json['bitrate'] as num?)?.toInt() ?? 0,
      mimeType: json['mimeType'] as String? ?? '',
    );
  }
}

/// Player JS transform operations
class _PlayerJsTransform {
  final List<_TransformOp> operations;
  final DateTime _createdAt = DateTime.now();

  _PlayerJsTransform(this.operations);

  bool get isExpired => DateTime.now().difference(_createdAt) > const Duration(hours: 6);

  /// Apply transform to n-parameter
  String? apply(String nParam) {
    if (operations.isEmpty) return null;
    
    var chars = nParam.split('');
    
    for (final op in operations) {
      switch (op.name) {
        case 'reverse':
          chars = chars.reversed.toList();
          break;
        case 'slice':
          if (op.args.isNotEmpty) {
            final start = int.tryParse(op.args[0]) ?? 0;
            chars = start >= 0 ? chars.skip(start).toList() : chars.take(chars.length + start).toList();
          }
          break;
        case 'splice':
          if (op.args.length >= 2) {
            final start = int.tryParse(op.args[0]) ?? 0;
            final count = int.tryParse(op.args[1]) ?? 0;
            if (start >= 0 && start < chars.length) {
              chars.removeRange(start, (start + count).clamp(0, chars.length));
            }
          }
          break;
        case 'swap':
          if (op.args.length >= 2) {
            final i = int.tryParse(op.args[0]) ?? 0;
            final j = int.tryParse(op.args[1]) ?? 0;
            if (i >= 0 && i < chars.length && j >= 0 && j < chars.length) {
              final temp = chars[i];
              chars[i] = chars[j];
              chars[j] = temp;
            }
          }
          break;
        default:
          debugPrint('[YouTubeStreamExtractor] Unknown transform op: ${op.name}');
          return null;
      }
    }
    
    return chars.join('');
  }
}

/// Single transform operation
class _TransformOp {
  final String name;
  final List<String> args;

  _TransformOp(this.name, this.args);
}

