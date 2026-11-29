import 'dart:async';

import '../../services/extractor_service.dart';
import 'import_models.dart';
import 'playlist_fetcher.dart';

/// YouTube / YouTube Music playlist fetcher.
///
/// Uses Invidious first (proxied, hides user IP). Individual track streams are
/// always resolved later through the proxy-only tiers in [ExtractorService];
/// playlists are fetched from metadata APIs only, never from direct CDN URLs.
class YouTubeFetcher extends BasePlaylistFetcher {
  YouTubeFetcher({super.client, required this.extractor});

  final ExtractorService extractor;

  static final _playlistIdRegex = RegExp(
    r'[?&]list=([a-zA-Z0-9_-]+)',
    caseSensitive: false,
  );

  @override
  bool canHandle(Uri url) {
    final host = url.host.toLowerCase();
    return host == 'www.youtube.com' ||
        host == 'youtube.com' ||
        host == 'm.youtube.com' ||
        host == 'music.youtube.com' ||
        host == 'youtu.be';
  }

  @override
  Future<ImportedPlaylist> fetch(Uri url) async {
    final playlistId = _extractPlaylistId(url);
    if (playlistId == null) {
      throw ImportException('No playlist ID found in URL', source: 'youtube');
    }

    final sourceUrl = 'https://www.youtube.com/playlist?list=$playlistId';

    // Try Invidious first (proxied, hides IP).
    final items = <Map<String, dynamic>>[];
    var page = 1;
    while (true) {
      final pageItems = await _fetchInvidiousPage(playlistId, page);
      if (pageItems.isEmpty) break;
      items.addAll(pageItems);
      page++;
      // Invidious returns up to ~20 videos per page; stop if we got fewer.
      if (pageItems.length < 20) break;
      if (page > 50) break; // safety cap
    }

    if (items.isEmpty) {
      throw ImportException(
        'No working proxy instance is available for that playlist. Add a '
        'personal proxy server in Settings → Proxy servers or try again later.',
        source: 'youtube',
      );
    }

    final tracks = items.map((item) {
      final videoId = (item['videoId'] ?? '').toString();
      return ImportedTrack(
        title: (item['title'] ?? 'Untitled').toString(),
        artists: [(item['author'] ?? 'Unknown artist').toString()],
        duration: item['durationSeconds'] != null
            ? Duration(seconds: (item['durationSeconds'] as num).toInt())
            : null,
        sourceId: videoId.isNotEmpty ? videoId : null,
        directYoutubeId: videoId.isNotEmpty ? videoId : null,
        sourceUrl: 'https://www.youtube.com/watch?v=$videoId',
      );
    }).toList();

    return ImportedPlaylist(
      source: 'youtube',
      sourceId: playlistId,
      sourceUrl: sourceUrl,
      name: 'YouTube Playlist',
      owner: extractor.lastWorkingInstance,
      trackCount: tracks.length,
      tracks: tracks,
    );
  }

  String? _extractPlaylistId(Uri url) {
    final match = _playlistIdRegex.firstMatch(url.toString());
    if (match != null) return match.group(1);
    return null;
  }

  /// Fetches one page of playlist items from Invidious.
  Future<List<Map<String, dynamic>>> _fetchInvidiousPage(
      String playlistId, int page) async {
    try {
      return await extractor.resolveYouTubePlaylist(playlistId, page: page);
    } catch (_) {
      return <Map<String, dynamic>>[];
    }
  }
}
