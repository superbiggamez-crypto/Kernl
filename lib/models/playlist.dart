import 'package:kernl/models/track.dart';

/// A user-created or imported playlist.
class Playlist {
  final String id;
  final String name;
  final String? coverUrl;
  final String? sourceUrl; // original public playlist URL (for re-sync)
  final String source; // 'spotify', 'youtube', 'soundcloud', 'manual', 'local'
  final String? owner; // playlist owner/curator name
  final DateTime createdAt;
  final DateTime updatedAt;

  Playlist({
    required this.id,
    required this.name,
    this.coverUrl,
    this.sourceUrl,
    this.source = 'local',
    this.owner,
    required this.createdAt,
    required this.updatedAt,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'coverUrl': coverUrl,
        'sourceUrl': sourceUrl,
        'source': source,
        'owner': owner,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory Playlist.fromJson(Map<String, dynamic> json) => Playlist(
        id: json['id'] as String,
        name: json['name'] as String,
        coverUrl: json['coverUrl'] as String?,
        sourceUrl: json['sourceUrl'] as String?,
        source: json['source'] as String? ?? 'local',
        owner: json['owner'] as String?,
        createdAt: DateTime.parse(json['createdAt'] as String),
        updatedAt: DateTime.parse(json['updatedAt'] as String),
      );
}

/// A track stored inside a playlist, with match metadata.
class PlaylistTrack {
  final String playlistId;
  final int position;
  final Track track;
  final double? matchScore;
  final String? originalTitle;
  final String? originalArtist;

  PlaylistTrack({
    required this.playlistId,
    required this.position,
    required this.track,
    this.matchScore,
    this.originalTitle,
    this.originalArtist,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'playlistId': playlistId,
        'position': position,
        'track': track.toJson(),
        'matchScore': matchScore,
        'originalTitle': originalTitle,
        'originalArtist': originalArtist,
      };

  factory PlaylistTrack.fromJson(Map<String, dynamic> json) {
    final trackJson = json['track'] as Map<String, dynamic>;
    return PlaylistTrack(
      playlistId: json['playlistId'] as String,
      position: json['position'] as int,
      track: Track.fromJson(trackJson),
      matchScore: (json['matchScore'] as num?)?.toDouble(),
      originalTitle: json['originalTitle'] as String?,
      originalArtist: json['originalArtist'] as String?,
    );
  }
}
