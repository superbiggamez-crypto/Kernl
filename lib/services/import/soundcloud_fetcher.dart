import 'dart:async';

import '../../services/extractor_service.dart';
import 'import_models.dart';
import 'playlist_fetcher.dart';

/// SoundCloud playlist fetcher.
///
/// Uses the public api-v2.soundcloud.com/resolve endpoint (client ID
/// auto-detected by [ExtractorService]). SoundCloud tracks are exact — no
/// matching is needed.
class SoundCloudFetcher extends BasePlaylistFetcher {
  SoundCloudFetcher({super.client, required this.extractor});

  final ExtractorService extractor;

  static final _soundcloudHosts = <String>[
    'soundcloud.com',
    'www.soundcloud.com',
    'm.soundcloud.com',
    'on.soundcloud.com',
  ];

  @override
  bool canHandle(Uri url) {
    return _soundcloudHosts.contains(url.host.toLowerCase());
  }

  @override
  Future<ImportedPlaylist> fetch(Uri url) async {
    final data = await extractor.resolveSoundCloudPlaylist(url.toString());

    final tracks = (data['tracks'] as List<dynamic>).map((t) {
      return ImportedTrack(
        title: (t['title'] ?? 'Untitled').toString(),
        artists: [(t['artist'] ?? 'Unknown artist').toString()],
        duration: t['durationSeconds'] != null
            ? Duration(seconds: (t['durationSeconds'] as num).toInt())
            : null,
        sourceId: (t['id'] ?? '').toString().isNotEmpty
            ? (t['id'] ?? '').toString()
            : null,
        sourceUrl: (t['permalinkUrl'] ?? '').toString().isNotEmpty
            ? (t['permalinkUrl'] ?? '').toString()
            : null,
      );
    }).toList();

    return ImportedPlaylist(
      source: 'soundcloud',
      sourceId: data['id'] ?? '',
      sourceUrl: url.toString(),
      name: (data['title'] ?? 'SoundCloud Playlist').toString(),
      owner: (data['owner'] ?? '').toString().isNotEmpty
          ? (data['owner'] as String).toString()
          : null,
      coverUrl: (data['artworkUrl'] ?? '').toString().isNotEmpty
          ? (data['artworkUrl'] as String).toString()
          : null,
      trackCount: tracks.length,
      tracks: tracks,
    );
  }
}
