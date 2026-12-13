/// Result of parsing a public playlist page from any source.
class ImportedPlaylist {
  final String source; // 'spotify', 'youtube', 'soundcloud', 'deezer', 'apple', 'manual'
  final String sourceId; // platform playlist id
  final String sourceUrl; // canonical public URL
  final String name;
  final String? owner;
  final String? coverUrl;
  final int trackCount;
  final List<ImportedTrack> tracks;

  ImportedPlaylist({
    required this.source,
    required this.sourceId,
    required this.sourceUrl,
    required this.name,
    this.owner,
    this.coverUrl,
    required this.trackCount,
    required this.tracks,
  });
}

/// A single track from a public playlist, before matching to Kernl's catalog.
class ImportedTrack {
  final String title;
  final List<String> artists; // primary artist first
  final String? album;
  final Duration? duration;
  final String? isrc;
  final String? sourceId; // platform track id (youtube video id, soundcloud id, etc.)
  final String? directYoutubeId; // youtube video id when known (exact match)
  final String? sourceUrl; // platform track page URL

  ImportedTrack({
    required this.title,
    required this.artists,
    this.album,
    this.duration,
    this.isrc,
    this.sourceId,
    this.directYoutubeId,
    this.sourceUrl,
  });

  /// Primary artist (first in list).
  String get primaryArtist => artists.isNotEmpty ? artists.first : 'Unknown artist';

  /// Query-friendly display string: "Artist - Title".
  String get queryString => '$primaryArtist - $title';
}
