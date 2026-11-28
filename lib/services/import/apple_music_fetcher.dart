import 'dart:async';
import 'dart:convert';

import 'import_models.dart';
import 'playlist_fetcher.dart';

/// Apple Music playlist fetcher.
///
/// Fetches the public playlist page and parses embedded JSON for title,
/// artist, and duration. No API key required.
class AppleMusicFetcher extends BasePlaylistFetcher {
  AppleMusicFetcher({super.client});

  static final _playlistIdRegex = RegExp(
    r'music\.apple\.com/[a-z]{2}/playlist/[^/]+/pl\.[a-z0-9]+',
    caseSensitive: false,
  );

  @override
  bool canHandle(Uri url) {
    return _playlistIdRegex.hasMatch(url.toString());
  }

  @override
  Future<ImportedPlaylist> fetch(Uri url) async {
    final response = await get(uri: url);
    final html = response.body;

    // Apple Music embeds data in a <script> tag with id "serialized-server-data".
    final data = _parseAppleMusicData(html);
    if (data == null) {
      throw const ImportException(
        'Could not parse Apple Music playlist data.',
        source: 'apple',
      );
    }

    final name = _extractString(data, ['data', 'title']) ?? 'Apple Music Playlist';
    final curator = _extractString(data, ['data', 'curatorName']);
    final artworkUrl = _extractArtworkUrl(data);

    final tracks = <ImportedTrack>[];
    _collectAppleMusicTracks(data, tracks);

    // Dedupe by track id.
    final seen = <String>{};
    final unique = <ImportedTrack>[];
    for (final t in tracks) {
      final key = t.sourceId ?? t.queryString;
      if (key.isNotEmpty && seen.contains(key)) continue;
      seen.add(key);
      unique.add(t);
    }

    return ImportedPlaylist(
      source: 'apple',
      sourceId: _extractPlaylistId(url) ?? '',
      sourceUrl: url.toString(),
      name: name,
      owner: (curator != null && curator.isNotEmpty) ? curator : null,
      coverUrl: (artworkUrl != null && artworkUrl.isNotEmpty) ? artworkUrl : null,
      trackCount: unique.length,
      tracks: unique,
    );
  }

  String? _extractPlaylistId(Uri url) {
    final path = url.path;
    final match = RegExp(r'/pl\.([a-z0-9]+)', caseSensitive: false)
        .firstMatch(path);
    if (match != null) return match.group(1);
    return null;
  }

  /// Parses the serialized-server-data JSON from Apple Music's page.
  Map<String, dynamic>? _parseAppleMusicData(String html) {
    final startMarker = '<script id="serialized-server-data" type="application/json">';
    final endMarker = '</script>';
    var start = html.indexOf(startMarker);
    if (start == -1) {
      // Fallback: try __NEXT_DATA__ style.
      start = html.indexOf('<script id="__NEXT_DATA__"');
    }
    if (start == -1) return null;
    final contentStart = html.indexOf('>', start);
    if (contentStart == -1) return null;
    final end = html.indexOf(endMarker, contentStart + 1);
    if (end == -1) return null;
    final jsonStr = html.substring(contentStart + 1, end);
    try {
      return jsonDecode(jsonStr) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Recursively walks the Apple Music data structure to find track objects.
  void _collectAppleMusicTracks(dynamic node, List<ImportedTrack> out) {
    if (node is Map<String, dynamic>) {
      // A track object typically has 'name', 'artistName', 'trackId'.
      if (node.containsKey('trackName') &&
          node.containsKey('artistName')) {
        final trackId = (node['trackId'] ?? '').toString();
        final artists = <String>[];
        final artistName = (node['artistName'] ?? '').toString();
        if (artistName.isNotEmpty) artists.add(artistName);
        // Also check for 'artists' array.
        final artistsList = node['artists'];
        if (artistsList is List) {
          for (final a in artistsList) {
            if (a is Map) {
              final name = (a['name'] ?? '').toString();
              if (name.isNotEmpty && !artists.contains(name)) {
                artists.add(name);
              }
            }
          }
        }
        final durationMs = (node['durationInMillis'] ?? 0) as num?;
        final album = (node['albumName'] ?? '').toString();
        final isrc = (node['isrc'] ?? '').toString();

        out.add(ImportedTrack(
          title: (node['trackName'] ?? 'Untitled').toString(),
          artists: artists.isNotEmpty ? artists : ['Unknown artist'],
          album: album.isNotEmpty ? album : null,
          duration: durationMs != null
              ? Duration(milliseconds: durationMs.toInt())
              : null,
          isrc: isrc.isNotEmpty ? isrc : null,
          sourceId: trackId.isNotEmpty ? trackId : null,
          sourceUrl: trackId.isNotEmpty
              ? 'https://music.apple.com/us/track/$trackId'
              : null,
        ));
        return;
      }
      // Otherwise recurse.
      for (final v in node.values) {
        _collectAppleMusicTracks(v, out);
      }
    } else if (node is List) {
      for (final item in node) {
        _collectAppleMusicTracks(item, out);
      }
    }
  }

  String? _extractArtworkUrl(Map<String, dynamic> data) {
    // Look for artwork URL in nested data.
    final artwork = data['artwork'] as Map<String, dynamic>?;
    if (artwork != null) {
      final url = artwork['url'] as String?;
      if (url != null && url.isNotEmpty) return url;
    }
    return null;
  }

  /// Walks a nested map/list to find a string at a path.
  String? _extractString(Map<String, dynamic> root, List<String> path) {
    dynamic current = root;
    for (final key in path) {
      if (current is! Map) return null;
      current = current[key];
      if (current == null) return null;
    }
    return current.toString().isEmpty ? null : current.toString();
  }
}
