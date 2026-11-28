import 'dart:async';
import 'dart:convert';

import 'import_models.dart';
import 'playlist_fetcher.dart';

/// Deezer playlist fetcher.
///
/// Uses the public Deezer API (no key required):
///   https://api.deezer.com/playlist/{id}
///   https://api.deezer.com/playlist/{id}/tracks?index=N&limit=100
class DeezerFetcher extends BasePlaylistFetcher {
  DeezerFetcher({super.client});

  static final _playlistIdRegex = RegExp(
    r'deezer\.com/playlist/(\d+)',
    caseSensitive: false,
  );

  static const _base = 'https://api.deezer.com';

  @override
  bool canHandle(Uri url) {
    return _playlistIdRegex.hasMatch(url.toString());
  }

  @override
  Future<ImportedPlaylist> fetch(Uri url) async {
    final playlistId = _extractPlaylistId(url);
    if (playlistId == null) {
      throw const ImportException(
        'No playlist ID found in Deezer URL.',
        source: 'deezer',
      );
    }

    // Fetch playlist metadata.
    final metaResponse = await get(
      uri: Uri.parse('$_base/playlist/$playlistId'),
    );
    final meta = jsonDecode(metaResponse.body) as Map<String, dynamic>;
    final title = (meta['title'] ?? 'Deezer Playlist').toString();
    final owner = (meta['user']?['name'] ?? '').toString();
    final artworkUrl = (meta['picture_medium'] ?? '').toString();

    // Fetch all tracks with pagination (index/limit).
    final tracks = <ImportedTrack>[];
    var index = 0;
    const limit = 100;
    while (true) {
      final trackResponse = await get(
        uri: Uri.parse(
          '$_base/playlist/$playlistId/tracks?index=$index&limit=$limit',
        ),
      );
      final data = jsonDecode(trackResponse.body) as Map<String, dynamic>;
      final dataList = (data['data'] ?? <dynamic>[]) as List<dynamic>;
      if (dataList.isEmpty) break;
      for (final t in dataList) {
        if (t is! Map) continue;
        final artist = (t['artist'] ?? <String, dynamic>{}) as Map;
        tracks.add(ImportedTrack(
          title: (t['title'] ?? 'Untitled').toString(),
          artists: [(artist['name'] ?? 'Unknown artist').toString()],
          album: (t['album']?['title'] ?? '').toString().isEmpty
              ? null
              : (t['album']?['title'] ?? '').toString(),
          duration: t['duration'] != null
              ? Duration(seconds: (t['duration'] as num).toInt())
              : null,
          isrc: (t['isrc'] ?? '').toString().isEmpty
              ? null
              : (t['isrc'] ?? '').toString(),
          sourceId: (t['id'] ?? '').toString().isEmpty
              ? null
              : (t['id'] ?? '').toString(),
          sourceUrl: (t['link'] ?? '').toString().isEmpty
              ? null
              : (t['link'] ?? '').toString(),
        ));
      }
      index += limit;
      if (dataList.length < limit) break;
      if (index > 2000) break; // safety cap
    }

    return ImportedPlaylist(
      source: 'deezer',
      sourceId: playlistId,
      sourceUrl: url.toString(),
      name: title,
      owner: owner.isNotEmpty ? owner : null,
      coverUrl: artworkUrl.isNotEmpty ? artworkUrl : null,
      trackCount: tracks.length,
      tracks: tracks,
    );
  }

  String? _extractPlaylistId(Uri url) {
    final match = _playlistIdRegex.firstMatch(url.toString());
    if (match != null) return match.group(1);
    return null;
  }
}
