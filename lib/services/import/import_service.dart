import 'dart:async';

import '../../models/playlist.dart';
import '../../services/playlist_storage.dart';
import '../extractor_service.dart';
import 'import_models.dart';
import 'link_normalizer.dart';
import 'playlist_fetcher.dart';
import 'soundcloud_fetcher.dart';
import 'track_matcher.dart';
import 'youtube_fetcher.dart';
import 'deezer_fetcher.dart';
import 'spotify_fetcher.dart';
import 'apple_music_fetcher.dart';

/// Import status values.
enum ImportStatus { idle, fetching, matching, reviewing, done, error }

/// Result of an import session.
class ImportSession {
  final ImportedPlaylist playlist;
  final List<MatchResult> matches;
  final ImportStatus status;
  final String? error;

  ImportSession({
    required this.playlist,
    required this.matches,
    this.status = ImportStatus.idle,
    this.error,
  });

  int get matchedCount => matches.where((m) => m.isMatched).length;
  int get reviewCount => matches.where((m) => m.needsReview).length;
  int get notFoundCount => matches.where((m) => m.notFound).length;
}

/// Orchestrates the playlist import flow: normalise → fetch → match → save.
class ImportService {
  ImportService({
    required this.extractor,
    required this.storage,
    List<PlaylistFetcher>? fetchers,
  })  : _fetchers = fetchers ?? <PlaylistFetcher>[
          YouTubeFetcher(extractor: extractor),
          SoundCloudFetcher(extractor: extractor),
          DeezerFetcher(),
          SpotifyFetcher(),
          AppleMusicFetcher(),
        ],
        _normalizer = LinkNormalizer(),
        _matcher = TrackMatcher(extractor);

  final ExtractorService extractor;
  final PlaylistStorage storage;
  final List<PlaylistFetcher> _fetchers;
  final LinkNormalizer _normalizer;
  final TrackMatcher _matcher;

  void registerFetcher(PlaylistFetcher fetcher) {
    _fetchers.add(fetcher);
  }

  PlaylistFetcher? _fetcherFor(Uri url) {
    for (final f in _fetchers) {
      if (f.canHandle(url)) return f;
    }
    return null;
  }

  /// Normalise a raw link string and return the canonical URI.
  Future<Uri> normaliseLink(String raw) async {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null) {
      throw const ImportException('That does not look like a valid link.');
    }
    return _normalizer.normalise(uri);
  }

  /// Detect the source and fetch the playlist.
  Future<ImportedPlaylist> fetchPlaylist(Uri url) async {
    final fetcher = _fetcherFor(url);
    if (fetcher == null) {
      throw const ImportException(
        'Unsupported source. Try Spotify, YouTube, SoundCloud, Deezer or Apple Music.',
      );
    }
    return fetcher.fetch(url);
  }

  /// Match all imported tracks against the catalog.
  Future<List<MatchResult>> matchTracks(
    List<ImportedTrack> tracks, {
    void Function(int matched, int total)? onProgress,
  }) async {
    return _matcher.matchAll(tracks, onProgress: onProgress);
  }

  /// Save a matched playlist to storage and return the Playlist object.
  Future<Playlist> savePlaylist({
    required ImportedPlaylist imported,
    required List<MatchResult> matches,
    required String playlistName,
  }) async {
    final playlistId = 'import_${DateTime.now().millisecondsSinceEpoch}';
    final now = DateTime.now();

    final playlist = Playlist(
      id: playlistId,
      name: playlistName,
      coverUrl: imported.coverUrl,
      sourceUrl: imported.sourceUrl,
      source: imported.source,
      createdAt: now,
      updatedAt: now,
    );
    await storage.savePlaylist(playlist);

    final playlistTracks = <PlaylistTrack>[];
    for (var i = 0; i < matches.length; i++) {
      final m = matches[i];
      if (m.match == null) continue;
      playlistTracks.add(PlaylistTrack(
        playlistId: playlistId,
        position: i,
        track: m.match!,
        matchScore: m.score,
        originalTitle: m.source.title,
        originalArtist: m.source.primaryArtist,
      ));
    }
    await storage.savePlaylistTracks(playlistId, playlistTracks);

    return playlist;
  }
}
