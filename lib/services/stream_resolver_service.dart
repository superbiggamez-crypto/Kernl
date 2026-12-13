/// Resolves a [Track] to a playable stream URL with tier failover and caching.
///
/// Resolution order per track:
///   1. Memory/disk cache — instant hit, zero network.
///   2. Invidious direct (local=false) — fastest, may 403 on IP-locked videos.
///   3. Invidious proxied (local=true) — slower but bypasses 403.
///   4. Piped /api/v1/streams/:id — proxied, no Google request from client.
///   5. Cobalt POST / with downloadMode=audio — transcoded MP3 tunnel.
///
/// Every candidate is range-probed (2s, 1KB) before being handed to the
/// player so a dead URL never stalls playback.
library kernl.stream_resolver_service;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

import 'extractor_service.dart';
import 'instance_manager.dart';
import '../models/track.dart';

const Duration _streamCacheTtl = Duration(hours: 6);
const Duration _probeTimeout = Duration(seconds: 2);

/// One resolved, probe-validated stream.
class ResolvedStream {
  const ResolvedStream({
    required this.url,
    required this.headers,
    required this.source,
    required this.expiresAt,
  });

  final String url;
  final Map<String, String> headers;
  /// 'invidious', 'piped', or 'cobalt'
  final String source;
  final DateTime expiresAt;

  bool get isFresh => expiresAt.isAfter(DateTime.now());
}

class StreamResolverService {
  StreamResolverService(this._instanceManager, this._extractor);

  final MultiTierInstanceManager _instanceManager;
  final ExtractorService _extractor;

  final Map<String, _CachedStream> _memoryCache = <String, _CachedStream>{};
  String? _cacheDir;

  /// Initialize disk cache directory. Safe to call after first frame.
  Future<void> init() async {
    try {
      _cacheDir = (await getTemporaryDirectory()).path;
    } catch (_) {
      // Disk cache unavailable; memory cache only.
    }
  }

  /// Resolves [track] to a playable stream. Returns cached result instantly if
  /// available; otherwise runs the tier failover chain.
  Future<ResolvedStream> resolve(Track track) async {
    final key = '${track.source}|${track.id}';

    // 1. Cache hit.
    final cached = _memoryCache[key];
    if (cached != null && cached.stream.isFresh) {
      return cached.stream;
    }
    final diskCached = await _readDiskCache(key);
    if (diskCached != null && diskCached.isFresh) {
      _memoryCache[key] = _CachedStream(diskCached);
      return diskCached;
    }

    // 2. Tier failover chain.
    final stream = await _resolveWithFailover(track);

    // 3. Cache the winner.
    _memoryCache[key] = _CachedStream(stream);
    await _writeDiskCache(key, stream);
    return stream;
  }

  Future<ResolvedStream> _resolveWithFailover(Track track) async {
    // Try Invidious tier: direct first, then proxied (local=true).
    ResolvedStream? invidiousResult;
    try {
      invidiousResult = await _instanceManager.executeWithFailover<ResolvedStream>(
        (base) async => _resolveInvidious(base, track, proxied: false),
        tier: InstanceTier.invidious,
      );
    } catch (e) {
      // Fall through to proxied Invidious.
    }
    if (invidiousResult != null) return invidiousResult;

    try {
      invidiousResult = await _instanceManager.executeWithFailover<ResolvedStream>(
        (base) async => _resolveInvidious(base, track, proxied: true),
        tier: InstanceTier.invidious,
      );
    } catch (e) {
      // Fall through to Piped.
    }
    if (invidiousResult != null) return invidiousResult;

    // Try Piped tier.
    try {
      return await _instanceManager.executeWithFailover<ResolvedStream>(
        (base) async => _resolvePiped(base, track),
        tier: InstanceTier.piped,
      );
    } catch (e) {
      // Fall through to Cobalt.
    }

    // Try Cobalt tier.
    return await _instanceManager.executeWithFailover<ResolvedStream>(
      (base) async => _resolveCobalt(base, track),
      tier: InstanceTier.cobalt,
    );
  }

  //--------------------------------------------------------------------------
  // Tier resolvers
  //--------------------------------------------------------------------------

  Future<ResolvedStream> _resolveInvidious(
    String base,
    Track track, {
    required bool proxied,
  }) async {
    final local = proxied ? '&local=true' : '';
    final response = await _instanceManager.dio.get(
      '$base/api/v1/videos/${track.id}?prettyPrint=false$local',
      cancelToken: CancelToken(), // per-request token so a hung call can die
    ).timeout(_probeTimeout);
    if (response.statusCode != 200) {
      throw Exception('Invidious resolve failed (HTTP ${response.statusCode})');
    }
    MultiTierInstanceManager.assertJsonBody(
        response.data, 'Invidious /api/v1/videos');
    final data = response.data is Map
        ? response.data
        : jsonDecode(response.data.toString()) as Map<String, dynamic>;
    final formats = (data['adaptiveFormats'] ?? <dynamic>[])
        .whereType<Map>()
        .where((f) => (f['mimeType'] ?? '').toString().contains('audio/mp4'))
        .toList();
    // Prefer itag 140 (AAC-LC 128kbps), then highest bitrate.
    formats.sort((a, b) {
      final aPref = (a['itag'] == 140) ? 1 : 0;
      final bPref = (b['itag'] == 140) ? 1 : 0;
      if (aPref != bPref) return bPref - aPref;
      return _toInt(b['bitrate']).compareTo(_toInt(a['bitrate']));
    });
    if (formats.isEmpty) {
      throw Exception('No audio/mp4 format from Invidious');
    }
    final url = formats.first['url'] as String;
    final resolvedUrl = _absoluteStreamUrl(base, url);
    await _probeUrl(resolvedUrl, 'youtube');
    return ResolvedStream(
      url: resolvedUrl,
      headers: {
        'User-Agent':
            'Mozilla/5.0 (iPhone; CPU iPhone OS 15_0 like Mac OS X) '
            'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.0 '
            'Mobile/15E148 Safari/604.1',
        'Referer': 'https://www.youtube.com/',
        'Accept': '*/*',
      },
      source: 'invidious',
      expiresAt: DateTime.now().add(_streamCacheTtl),
    );
  }

  Future<ResolvedStream> _resolvePiped(String base, Track track) async {
    final response = await _instanceManager.dio.get(
      '$base/api/v1/streams/${track.id}',
    ).timeout(_probeTimeout);
    if (response.statusCode != 200) {
      throw Exception('Piped resolve failed (HTTP ${response.statusCode})');
    }
    MultiTierInstanceManager.assertJsonBody(
        response.data, 'Piped /api/v1/streams');
    final data = response.data is Map
        ? response.data
        : jsonDecode(response.data.toString()) as Map<String, dynamic>;
    final audioStreams = (data['audioStreams'] ?? <dynamic>[])
        .whereType<Map>()
        .where((f) => (f['mimeType'] ?? '').toString().contains('audio/mp4'))
        .toList();
    if (audioStreams.isEmpty) {
      throw Exception('No audio/mp4 stream from Piped');
    }
    audioStreams.sort((a, b) =>
        _toInt(b['bitrate']).compareTo(_toInt(a['bitrate'])));
    final url = audioStreams.first['url'] as String;
    await _probeUrl(url, 'youtube');
    return ResolvedStream(
      url: url,
      headers: {
        'User-Agent':
            'Mozilla/5.0 (iPhone; CPU iPhone OS 15_0 like Mac OS X) '
            'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.0 '
            'Mobile/15E148 Safari/604.1',
        'Accept': '*/*',
      },
      source: 'piped',
      expiresAt: DateTime.now().add(_streamCacheTtl),
    );
  }

  Future<ResolvedStream> _resolveCobalt(String base, Track track) async {
    final body = jsonEncode(<String, dynamic>{
      'url': 'https://www.youtube.com/watch?v=${track.id}',
      'downloadMode': 'audio',
      'audioFormat': 'mp3',
      'alwaysProxy': true,
      'audioBitrate': '128',
    });
    final response = await _instanceManager.dio.post(
      '$base/',
      data: body,
      options: Options(
        contentType: 'application/json',
        headers: <String, String>{
          'Accept': 'application/json',
        },
      ),
    ).timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw Exception('Cobalt resolve failed (HTTP ${response.statusCode})');
    }
    MultiTierInstanceManager.assertJsonBody(
        response.data, 'Cobalt POST /');
    final data = response.data is Map
        ? response.data
        : jsonDecode(response.data.toString()) as Map<String, dynamic>;
    final status = data['status']?.toString();
    String url;
    if (status == 'tunnel') {
      final tunnel = data['tunnel']?.toString() ?? '';
      if (tunnel.isEmpty) throw Exception('Cobalt tunnel URL empty');
      url = tunnel.startsWith('http') ? tunnel : '$base$tunnel';
    } else if (status == 'redirect') {
      url = data['url']?.toString() ?? '';
      if (url.isEmpty) throw Exception('Cobalt redirect URL empty');
    } else {
      url = data['url']?.toString() ?? '';
      if (url.isEmpty) throw Exception('Cobalt returned no URL');
    }
    await _probeUrl(url, 'youtube');
    return ResolvedStream(
      url: url,
      headers: {
        'User-Agent':
            'Mozilla/5.0 (iPhone; CPU iPhone OS 15_0 like Mac OS X) '
            'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.0 '
            'Mobile/15E148 Safari/604.1',
        'Accept': '*/*',
      },
      source: 'cobalt',
      expiresAt: DateTime.now().add(_streamCacheTtl),
    );
  }

  //--------------------------------------------------------------------------
  // Probe + cache helpers
  //--------------------------------------------------------------------------

  /// Range-probes [url] with a 1KB read. Throws if the URL is dead, 403'd, or
  /// returns non-audio content.
  Future<void> _probeUrl(String url, String source) async {
    final uri = Uri.parse(url);
    if (uri.scheme != 'https') {
      throw Exception('Refusing non-HTTPS stream');
    }
    // Dio GET with Range header; the 2s timeout bounds the wait.
    final resp = await _instanceManager.dio.get(
      url,
      options: Options(
        receiveTimeout: _probeTimeout,
        sendTimeout: _probeTimeout,
        headers: <String, String>{
          'Range': 'bytes=0-1023',
          'Accept': 'audio/*,*/*',
        },
      ),
    );
    final statusOk = resp.statusCode == 200 || resp.statusCode == 206;
    final type = (resp.headers.value('content-type') ?? '').toLowerCase();
    final typeOk = type.isEmpty ||
        type.startsWith('audio/') ||
        type.contains('mpegurl') ||
        type.contains('octet-stream') ||
        type.contains('mp4');
    final body = resp.data;
    final hasBytes = body is List && body.isNotEmpty;
    if (!statusOk || !typeOk || !hasBytes) {
      throw Exception(
        'Stream probe failed (HTTP ${resp.statusCode}, type: $type)',
      );
    }
  }

  String _absoluteStreamUrl(String base, String url) {
    final resolved = Uri.parse(base).resolve(url);
    final https = resolved.scheme == 'http'
        ? resolved.replace(scheme: 'https')
        : resolved;
    return https.toString();
  }

  int _toInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? 0;
    return 0;
  }

  Future<ResolvedStream?> _readDiskCache(String key) async {
    if (_cacheDir == null) return null;
    final file = File('$_cacheDir/stream_${_safeKey(key)}.json');
    if (!await file.exists()) return null;
    try {
      final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final expires = DateTime.parse(json['expiresAt'] as String);
      if (!expires.isAfter(DateTime.now())) return null;
      return ResolvedStream(
        url: json['url'] as String,
        headers: (json['headers'] as Map).cast<String, String>(),
        source: json['source'] as String,
        expiresAt: expires,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeDiskCache(String key, ResolvedStream stream) async {
    if (_cacheDir == null) return;
    try {
      final file = File('$_cacheDir/stream_${_safeKey(key)}.json');
      await file.writeAsString(jsonEncode(<String, dynamic>{
        'url': stream.url,
        'headers': stream.headers,
        'source': stream.source,
        'expiresAt': stream.expiresAt.toIso8601String(),
      }));
    } catch (_) {
      // Disk cache write failure is non-fatal.
    }
  }

  String _safeKey(String key) =>
      key.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
}

class _CachedStream {
  final ResolvedStream stream;
  _CachedStream(this.stream);
}
