/// A playable track with real metadata from YouTube or SoundCloud.
///
/// [streamUrl] is only a hint: it is never persisted and is re-resolved at
/// playback time because signed CDN URLs expire.
class Track {
  final String id;
  final String source;
  final String title;
  final String artist;

  /// Source channel ID (Invidious `authorId`). Used for artist pages.
  final String artistId;

  /// Network artwork URL. May be null when the source provides no artwork.
  final String? artworkUrl;

  /// Last resolved stream URL. Kept in memory only; may be empty.
  final String streamUrl;

  /// Absolute path of a completed offline download, when available.
  final String? localPath;

  final Duration duration;

  /// True when injected by Smart DJ (shown as a suggested song in the queue).
  final bool isSuggested;

  const Track({
    required this.id,
    required this.source,
    required this.title,
    required this.artist,
    this.artistId = '',
    this.artworkUrl,
    this.streamUrl = '',
    this.localPath,
    required this.duration,
    this.isSuggested = false,
  });

  String get displayTitle => title.trim().isEmpty ? 'Untitled' : title;
  String get displayArtist => artist.trim().isEmpty ? 'Unknown artist' : artist;
  bool get hasArtwork => artworkUrl != null && artworkUrl!.isNotEmpty;

  /// Duration as "M:SS".
  String get formattedDuration {
    final total = duration.inSeconds < 0 ? 0 : duration.inSeconds;
    return '${total ~/ 60}:${(total % 60).toString().padLeft(2, '0')}';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'source': source,
        'title': title,
        'artist': artist,
        'artistId': artistId,
        'artworkUrl': artworkUrl,
        'duration': duration.inSeconds,
        'isSuggested': isSuggested,
        if (localPath != null) 'localPath': localPath,
      };

  factory Track.fromJson(Map<String, dynamic> json) {
    final source = (json['source'] as String?) ?? 'youtube';
    return Track(
      id: (json['id'] as String?) ?? '',
      source: source,
      title: (json['title'] as String?) ?? 'Untitled',
      artist: (json['artist'] as String?) ?? 'Unknown artist',
      artistId: (json['artistId'] as String?) ?? '',
      artworkUrl: json['artworkUrl'] as String?,
      streamUrl: '',
      duration: Duration(seconds: (json['duration'] as num?)?.toInt() ?? 0),
      isSuggested: json['isSuggested'] as bool? ?? false,
      localPath: json['localPath'] as String?,
    );
  }

  /// Builds a song from an Invidious search/video response. Selects the best
  /// available thumbnail (largest width x height, preferring explicit
  /// high/medium quality) and falls back to the standard YouTube thumbnail.
  factory Track.fromInvidiousJson(Map<String, dynamic> json) {
    final id = (json['videoId'] ?? '').toString();
    final thumbnails = json['videoThumbnails'];
    final artworkUrl = _bestInvidiousThumbnail(thumbnails, id);
    return Track(
      id: id,
      source: 'youtube',
      title: (json['title'] ?? 'Untitled').toString(),
      artist: (json['authorName'] ?? json['author'] ?? 'Unknown artist').toString(),
      artistId: (json['authorId'] ?? json['channelId'] ?? '').toString(),
      artworkUrl: artworkUrl,
      streamUrl: '',
      duration: Duration(seconds: _toInt(json['lengthSeconds'])),
      isSuggested: false,
    );
  }

  static int _toInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? 0;
    return 0;
  }

  static String? _bestInvidiousThumbnail(dynamic thumbnails, String videoId) {
    if (thumbnails is List) {
      final candidates = <Map<String, dynamic>>[];
      for (final item in thumbnails) {
        if (item is Map && (item['url'] ?? '').toString().isNotEmpty) {
          candidates.add(item.cast<String, dynamic>());
        }
      }
      if (candidates.isNotEmpty) {
        candidates.sort((a, b) {
          final aQuality = _thumbnailQuality(a);
          final bQuality = _thumbnailQuality(b);
          if (aQuality != bQuality) return bQuality.compareTo(aQuality);
          final aArea = (_toInt(a['width']) * _toInt(a['height']));
          final bArea = (_toInt(b['width']) * _toInt(b['height']));
          return bArea.compareTo(aArea);
        });
        return candidates.first['url'] as String?;
      }
    }
    return 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg';
  }

  static int _thumbnailQuality(Map<String, dynamic> thumbnail) {
    final quality = (thumbnail['quality'] ?? '').toString().toLowerCase();
    switch (quality) {
      case 'maxres':
        return 4;
      case 'high':
        return 3;
      case 'medium':
        return 2;
      case 'default':
        return 1;
      default:
        return 0;
    }
  }

  Track copyWith({
    String? id,
    String? source,
    String? title,
    String? artist,
    String? artistId,
    String? artworkUrl,
    String? streamUrl,
    String? localPath,
    Duration? duration,
    bool? isSuggested,
  }) =>
      Track(
        id: id ?? this.id,
        source: source ?? this.source,
        title: title ?? this.title,
        artist: artist ?? this.artist,
        artistId: artistId ?? this.artistId,
        artworkUrl: artworkUrl ?? this.artworkUrl,
        streamUrl: streamUrl ?? this.streamUrl,
        localPath: localPath ?? this.localPath,
        duration: duration ?? this.duration,
        isSuggested: isSuggested ?? this.isSuggested,
      );

  @override
  String toString() =>
      'Track(id: $id, source: $source, title: $displayTitle, artist: $displayArtist)';

  /// Two tracks are the same if id + source match.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Track &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          source == other.source;

  @override
  int get hashCode => Object.hash(id, source);
}
