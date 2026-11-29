import 'dart:math';

import '../../models/track.dart';
import '../../services/history_manager.dart';
import 'listening_log.dart';

/// Computes taste profile from listening history with exponential time decay.
///
/// Affinity scores decay over time with a 30-day half-life, so recent listens
/// count more than old ones. The profile is used by the ranker to rank
/// candidate tracks for autoplay and recommendations.
class TasteProfile {
  TasteProfile._();
  static final TasteProfile instance = TasteProfile._();

  /// Half-life in days for taste decay. After 30 days, a play counts half as much.
  static const double _halfLifeDays = 30.0;

  /// Score weights for different listen outcomes.
  static const double _weightCompleted = 1.0;   // listened to >= 80%
  static const double _weightSkippedEarly = -1.0;   // skipped < 30s
  static const double _weightSkippedMid = -0.5;   // skipped 30s-80%
  static const double _weightReplayed = 0.5;      // played again
  static const double _weightAddedToPlaylist = 0.5; // added to playlist

  /// Computes an artist affinity score from listening history.
  /// Higher = more the user likes this artist.
  double artistAffinity(String trackId, String source) {
    final now = DateTime.now();
    double score = 0.0;

    for (final event in listeningLog.events) {
      if (event.trackId != trackId || event.source != source) continue;

      final daysOld = now.difference(event.lastPlayed).inDays / 24.0;
      final decay = pow(0.5, daysOld / _halfLifeDays);
      double eventScore = 0.0;

      if (event.completedPlay) {
        eventScore = _weightCompleted;
      } else if (event.skippedEarly) {
        eventScore = _weightSkippedEarly;
      } else if (event.listenPercent < 80.0) {
        eventScore = _weightSkippedMid;
      } else {
        eventScore = 0.3; // partial listen but not skip
      }

      if (event.replayed) eventScore += _weightReplayed;
      if (event.addedToPlaylist) eventScore += _weightAddedToPlaylist;

      score += eventScore * decay;
    }

    return score.clamp(-5.0, 5.0);
  }

  /// Computes a track affinity score from listening history.
  double trackAffinity(String trackId, String source) {
    final now = DateTime.now();
    double score = 0.0;

    for (final event in listeningLog.events) {
      if (event.trackId != trackId || event.source != source) continue;

      final daysOld = now.difference(event.lastPlayed).inDays / 24.0;
      final decay = pow(0.5, daysOld / _halfLifeDays);
      double eventScore = 0.0;

      if (event.completedPlay) {
        eventScore = _weightCompleted;
      } else if (event.skippedEarly) {
        eventScore = _weightSkippedEarly;
      } else if (event.listenPercent < 80.0) {
        eventScore = _weightSkippedMid;
      } else {
        eventScore = 0.3; // partial listen but not skip
      }

      if (event.replayed) eventScore += _weightReplayed;
      if (event.addedToPlaylist) eventScore += _weightAddedToPlaylist;

      score += eventScore * decay;
    }

    return score.clamp(-5.0, 5.0);
  }

  /// Returns true if the track should be excluded from recommendations
  /// because the user has explicitly disliked it or skipped it early recently.
  bool isDisliked(String trackId, String source) {
    final now = DateTime.now();
    for (final event in listeningLog.events) {
      if (event.trackId != trackId || event.source != source) continue;
      if (event.skippedEarly && now.difference(event.lastPlayed).inDays < 7) {
        return true; // skipped early within last 7 days
      }
    }
    return false;
  }

  /// Returns tracks that the user has explicitly liked (completed play >= 80%).
  List<String> get likedTrackIds {
    final ids = <String>{};
    for (final event in listeningLog.events) {
      if (event.completedPlay) {
        ids.add('${event.source}|${event.trackId}');
      }
    }
    return ids.toList();
  }

  /// Returns tracks played in the last 48 hours (for repeat prevention).
  List<String> get recentTrackIds {
    final now = DateTime.now();
    final ids = <String>{};
    for (final event in listeningLog.events) {
      if (now.difference(event.lastPlayed).inHours < 48) {
        ids.add('${event.source}|${event.trackId}');
      }
    }
    return ids.toList();
  }

  /// Returns tracks marked as "not interested" (skipped early).
  List<String> get skippedTrackIds {
    final ids = <String>{};
    for (final event in listeningLog.events) {
      if (event.skippedEarly) {
        ids.add('${event.source}|${event.trackId}');
      }
    }
    return ids.toList();
  }
}

/// Legacy getter for compatibility.
TasteProfile get tasteProfile => TasteProfile.instance;
