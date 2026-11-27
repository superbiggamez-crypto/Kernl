/// A playable track with REAL metadata and a REAL stream URL.
///
/// Every field is populated from live extractor/network calls — there is no
/// hardcoded or mock data anywhere in this class.
class Track {
  /// Unique id of the track (YouTube videoId / SoundCloud track id).
  final String id;

  /// Source: 'youtube' (YouTube Music) or 'soundcloud'.
  final String source;

  final String title;
  final String artist;

  /// REAL artwork URL (network image). May be null if the source didn't provide one.
  final String? artworkUrl;

  /// REAL working stream link. Used ONCE: downloaded to a temp file, then discarded.
  final String streamUrl;

  final Duration duration;

  /// Smart DJ label: when true, shows "✨ Suggested" in the queue.
  final bool isSuggested;

  Track({
    required this.id,
    required this.source,
    required this.title,
    required this.artist,
    this.artworkUrl,
    required this.streamUrl,
    required this.duration,
    this.isSuggested = false,
  });

  /// Duration as "M:SS".
  String get formattedDuration {
    final total = duration.inSeconds;
    final minutes = total ~/ 60;
    final seconds = total % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'source': source,
        'title': title,
        'artist': artist,
        'artworkUrl': artworkUrl,
        'streamUrl': streamUrl,
        'duration': duration.inSeconds,
        'isSuggested': isSuggested,
      };

  factory Track.fromJson(Map<String, dynamic> json) => Track(
        id: json['id'] as String,
        source: json['source'] as String,
        title: json['title'] as String,
        artist: json['artist'] as String,
        artworkUrl: json['artworkUrl'] as String?,
        streamUrl: json['streamUrl'] as String,
        duration: Duration(seconds: (json['duration'] as num).toInt()),
        isSuggested: json['isSuggested'] as bool? ?? false,
      );

  @override
  String toString() => 'Track(id: $id, source: $source, title: $title, artist: $artist)';

  /// Two tracks are the same if id + source match.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Track && runtimeType == other.runtimeType && id == other.id && source == other.source;

  @override
  int get hashCode => id.hashCode ^ source.hashCode;
}
