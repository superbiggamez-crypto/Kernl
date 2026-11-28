/// A single play-history record, persisted as JSON.
class PlayHistoryEntry {
  final String id;
  final String title;
  final String artist;
  final String source;
  String? artworkUrl;
  int durationSeconds;
  int playCount;
  DateTime lastPlayed;
  bool completedPlay;
  bool disliked;
  double listenPercent;

  PlayHistoryEntry({
    required this.id,
    required this.title,
    required this.artist,
    required this.source,
    this.artworkUrl,
    this.durationSeconds = 0,
    this.playCount = 0,
    required this.lastPlayed,
    this.completedPlay = false,
    this.disliked = false,
    this.listenPercent = 0.0,
  });

  String get key => '$source|$id';

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artist': artist,
        'source': source,
        'artworkUrl': artworkUrl,
        'durationSeconds': durationSeconds,
        'playCount': playCount,
        'lastPlayed': lastPlayed.toIso8601String(),
        'completedPlay': completedPlay,
        'disliked': disliked,
        'listenPercent': listenPercent,
      };

  factory PlayHistoryEntry.fromJson(Map<String, dynamic> json) {
    final rawDate = json['lastPlayed'] as String?;
    return PlayHistoryEntry(
      id: (json['id'] as String?) ?? '',
      title: (json['title'] as String?) ?? 'Untitled',
      artist: (json['artist'] as String?) ?? 'Unknown artist',
      source: (json['source'] as String?) ?? 'youtube',
      artworkUrl: json['artworkUrl'] as String?,
      durationSeconds: (json['durationSeconds'] as num?)?.toInt() ?? 0,
      playCount: (json['playCount'] as num?)?.toInt() ?? 0,
      lastPlayed: rawDate == null
          ? DateTime.fromMillisecondsSinceEpoch(0)
          : DateTime.tryParse(rawDate) ??
              DateTime.fromMillisecondsSinceEpoch(0),
      completedPlay: json['completedPlay'] as bool? ?? false,
      disliked: json['disliked'] as bool? ?? false,
      listenPercent: (json['listenPercent'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

const kHistoryKey = 'kernl_play_history';
const kRecentSearchesKey = 'kernl_recent_searches';
const kListenThresholdPercent = 80.0;
const kDislikeThresholdPercent = 30.0;
