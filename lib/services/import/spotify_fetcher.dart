import 'dart:async';
import 'dart:convert';

import 'import_models.dart';
import 'playlist_fetcher.dart';

/// Spotify playlist fetcher.
///
/// Fetches the public embed page `https://open.spotify.com/embed/playlist/{id}`
/// and parses the JSON in the `__NEXT_DATA__` script tag to get track title,
/// artists, and duration. No API key required.
///
/// Note: Spotify's embed may only return the first ~50 tracks for large
/// playlists; the UI warns the user when this happens.
class SpotifyFetcher extends BasePlaylistFetcher {
  SpotifyFetcher({super.client});

  static final _playlistIdRegex = RegExp(
    r'open\.spotify\.com/playlist/([a-zA-Z0-9]+)',
    caseSensitive: false,
  );

  static final _trackIdRegex = RegExp(
    r'open\.spotify\.com/track/([a-zA-Z0-9]+)',
    caseSensitive: false,
  );

  @override
  bool canHandle(Uri url) {
    return _playlistIdRegex.hasMatch(url.toString());
  }

  @override
  Future<ImportedPlaylist> fetch(Uri url) async {
    final playlistId = _extractPlaylistId(url);
    if (playlistId == null) {
      throw const ImportException(
        'No playlist ID found in Spotify URL.',
        source: 'spotify',
      );
    }

    final embedUrl = Uri.parse(
      'https://open.spotify.com/embed/playlist/$playlistId',
    );
    final response = await get(uri: embedUrl);
    final html = response.body;

    // Extract __NEXT_DATA__ JSON.
    final data = _parseNextData(html);
    if (data == null) {
      throw const ImportException(
        'Could not parse Spotify playlist data.',
        source: 'spotify',
      );
    }

    final name = _extractString(data, ['playlist', 'name']) ?? 'Spotify Playlist';
    final ownerName = _extractString(data, ['playlist', 'owner', 'profile', 'name']);
    final coverUrl = _extractString(data, ['playlist', 'images', '0', 'url']);

    // Walk the tracks data.
    final tracks = <ImportedTrack>[];
    _collectSpotifyTracks(data, tracks);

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
      source: 'spotify',
      sourceId: playlistId,
      sourceUrl: url.toString(),
      name: name,
      owner: (ownerName != null && ownerName.isNotEmpty) ? ownerName : null,
      coverUrl: (coverUrl != null && coverUrl.isNotEmpty) ? coverUrl : null,
      trackCount: unique.length,
      tracks: unique,
    );
  }

  String? _extractPlaylistId(Uri url) {
    final match = _playlistIdRegex.firstMatch(url.toString());
    if (match != null) return match.group(1);
    return null;
  }

  /// Parses the JSON inside <script id="__NEXT_DATA__" type="application/json">.
  Map<String, dynamic>? _parseNextData(String html) {
    const startMarker = '<script id="__NEXT_DATA__" type="application/json">';
    const endMarker = '</script>';
    final start = html.indexOf(startMarker);
    if (start == -1) return null;
    final contentStart = start + startMarker.length;
    final end = html.indexOf(endMarker, contentStart);
    if (end == -1) return null;
    final jsonStr = html.substring(contentStart, end);
    try {
      return jsonDecode(jsonStr) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Recursively walks the Next.js data structure to find track objects.
  void _collectSpotifyTracks(dynamic node, List<ImportedTrack> out) {
    if (node is Map<String, dynamic>) {
      // A track object has these keys.
      if (node.containsKey('uri') &&
          node.containsKey('name') &&
          node.containsKey('artists')) {
        final uri = (node['uri'] ?? '').toString();
        final trackId = _extractSpotifyId(uri);
        final artists = <String>[];
        final artistsList = node['artists'];
        if (artistsList is List) {
          for (final a in artistsList) {
            if (a is Map) {
              final name = (a['name'] ?? '').toString();
              if (name.isNotEmpty) artists.add(name);
            }
          }
        }
        final durationMs = (node['duration_ms'] ?? 0) as num?;
        final album = (node['album'] ?? <String, dynamic>{}) as Map?;
        final albumName =
            (album?['name'] ?? '').toString().isEmpty
                ? null
                : (album?['name'] ?? '').toString();

        out.add(ImportedTrack(
          title: (node['name'] ?? 'Untitled').toString(),
          artists: artists.isNotEmpty ? artists : ['Unknown artist'],
          album: albumName,
          duration: durationMs != null
              ? Duration(milliseconds: durationMs.toInt())
              : null,
          sourceId: trackId,
          sourceUrl: trackId != null
              ? 'https://open.spotify.com/track/$trackId'
              : null,
        ));
        return;
      }
      // Otherwise recurse.
      for (final v in node.values) {
        _collectSpotifyTracks(v, out);
      }
    } else if (node is List) {
      for (final item in node) {
        _collectSpotifyTracks(item, out);
      }
    }
  }

  String? _extractSpotifyId(String uri) {
    final match = _trackIdRegex.firstMatch(uri);
    if (match != null) return match.group(1);
    // URIs like "spotify:track:XXXX"
    final parts = uri.split(':');
    if (parts.length == 3 && parts[0] == 'spotify' && parts[1] == 'track') {
      return parts[2];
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
