import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/history_entry.dart';

/// Play history stored as a real JSON list in SharedPreferences.
/// No database — simple file-based storage as the spec requires.
class HistoryManager {
  HistoryManager._();
  static final HistoryManager instance = HistoryManager._();

  SharedPreferences? _prefs;

  Future<SharedPreferences> get _prefsAsync async {
    _prefs ??= await SharedPreferences.getInstance();
    return _prefs!;
  }

  /// Read all history entries.
  Future<List<PlayHistoryEntry>> getHistory() async {
    final prefs = await _prefsAsync;
    final jsonList = prefs.getStringList(kHistoryKey) ?? [];
    return jsonList
        .map((s) {
          try {
            return PlayHistoryEntry.fromJson(jsonDecode(s) as Map<String, dynamic>);
          } catch (_) {
            return null;
          }
        })
        .whereType<PlayHistoryEntry>()
        .toList()
      ..sort((a, b) => b.lastPlayed.compareTo(a.lastPlayed));
  }

  /// Find an entry by track id.
  Future<PlayHistoryEntry?> entryFor(String trackId) async {
    final all = await getHistory();
    return all.firstWhere((e) => e.id == trackId, orElse: () => throw StateError('not found'));
  }

  /// Is this artist disliked (user frequently skips before 30%)?
  Future<bool> isDisliked(String artist) async {
    final all = await getHistory();
    return all.any((e) => e.artist == artist && e.disliked);
  }

  /// Record a play event for a track.
  ///
  /// - playCount incremented when listenPercent >= 80%
  /// - completedPlay = true when the song finished naturally
  /// - disliked = true when skipped before 30%
  Future<void> recordPlay({
    required String trackId,
    required String title,
    required String artist,
    required String source,
    required double listenPercent,
    required bool completedPlay,
    String? artworkUrl,
    int durationSeconds = 0,
  }) async {
    final prefs = await _prefsAsync;
    final all = await getHistory();
    final skippedEarly = listenPercent <= kDislikeThresholdPercent;
    final incremented = listenPercent >= kListenThresholdPercent;

    PlayHistoryEntry? existing;
    for (final e in all) {
      if (e.id == trackId) {
        existing = e;
        break;
      }
    }

    if (existing != null) {
      existing.playCount = incremented ? existing.playCount + 1 : existing.playCount;
      existing.lastPlayed = DateTime.now();
      existing.completedPlay = completedPlay;
      existing.listenPercent = listenPercent;
      if (artworkUrl != null) existing.artworkUrl = artworkUrl;
      if (durationSeconds > 0) existing.durationSeconds = durationSeconds;
      if (skippedEarly) existing.disliked = true;
    } else {
      all.add(PlayHistoryEntry(
        id: trackId,
        title: title,
        artist: artist,
        source: source,
        artworkUrl: artworkUrl,
        durationSeconds: durationSeconds,
        playCount: incremented ? 1 : 0,
        lastPlayed: DateTime.now(),
        completedPlay: completedPlay,
        disliked: skippedEarly,
        listenPercent: listenPercent,
      ));
    }

    await _save(all, prefs);
  }

  /// Clear all history.
  Future<void> clearHistory() async {
    final prefs = await _prefsAsync;
    await prefs.remove(kHistoryKey);
  }

  Future<void> _save(List<PlayHistoryEntry> entries, SharedPreferences prefs) async {
    final jsonList = entries.map((e) => jsonEncode(e.toJson())).toList();
    await prefs.setStringList(kHistoryKey, jsonList);
  }
}
