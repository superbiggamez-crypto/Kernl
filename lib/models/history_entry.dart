/// A single play-history record, persisted to SharedPreferences as JSON.
///
/// Used by Smart DJ to learn listening habits and avoid disliked artists.
class PlayHistoryEntry {
  final String id;            // track id
  final String title;
  final String artist;
  final String source;        // 'youtube' or 'soundcloud'
  int playCount;              // incremented when user listens to >= 80%
  DateTime lastPlayed;        // mutable — updated on each play
  bool completedPlay;         // true when song finished naturally
  bool disliked;              // true when user skipped before 30%
  double listenPercent;       // 0..100 of the last listen

  PlayHistoryEntry({
    required this.id,
    required this.title,
    required this.artist,
    required this.source,
    this.playCount = 0,
    required this.lastPlayed,
    this.completedPlay = false,
    this.disliked = false,
    this.listenPercent = 0.0,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artist': artist,
        'source': source,
        'playCount': playCount,
        'lastPlayed': lastPlayed.toIso8601String(),
        'completedPlay': completedPlay,
        'disliked': disliked,
        'listenPercent': listenPercent,
      };

  factory PlayHistoryEntry.fromJson(Map<String, dynamic> json) => PlayHistoryEntry(
        id: json['id'] as String,
        title: json['title'] as String,
        artist: json['artist'] as String,
        source: json['source'] as String,
        playCount: (json['playCount'] as num).toInt(),
        lastPlayed: DateTime.parse(json['lastPlayed'] as String),
        completedPlay: json['completedPlay'] as bool? ?? false,
        disliked: json['disliked'] as bool? ?? false,
        listenPercent: (json['listenPercent'] as num).toDouble(),
      );
}

/// Key used in SharedPreferences.
const kHistoryKey = 'kernl_play_history';

/// Thresholds shared with Smart DJ / playback.
const kListenThresholdPercent = 80.0;   // >= 80% counts as a full listen
const kDislikeThresholdPercent = 30.0;  // <= 30% skip counts as disliked
