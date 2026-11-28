import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/history_entry.dart';

/// Fast, cached play history backed by SharedPreferences.
///
/// The first frame never waits on this service: callers read history when they
/// need it, and writes are serialised so two rapid skips cannot overwrite each
/// other.
class HistoryManager {
  HistoryManager._();
  static final HistoryManager instance = HistoryManager._();

  Future<SharedPreferences>? _prefsFuture;
  List<PlayHistoryEntry>? _cache;
  List<String> _recentSearches = <String>[];
  Future<void> _writeChain = Future<void>.value();

  Future<SharedPreferences> get _prefs {
    return _prefsFuture ??= SharedPreferences.getInstance();
  }

  Future<List<PlayHistoryEntry>> getHistory() async {
    final cache = _cache;
    if (cache != null) return List.unmodifiable(cache);

    final prefs = await _prefs;
    final strings = prefs.getStringList(kHistoryKey) ?? const <String>[];
    final entries = <PlayHistoryEntry>[];
    for (final raw in strings) {
      try {
        entries.add(PlayHistoryEntry.fromJson(jsonDecode(raw) as Map<String, dynamic>));
      } catch (_) {
        // Ignore corrupt legacy entries instead of crashing the app.
      }
    }
    entries.sort((a, b) => b.lastPlayed.compareTo(a.lastPlayed));
    _cache = entries;
    _recentSearches = prefs.getStringList(kRecentSearchesKey) ?? const <String>[];
    return List.unmodifiable(entries);
  }

  Future<PlayHistoryEntry?> entryFor(String trackId) async {
    final all = await getHistory();
    for (final entry in all) {
      if (entry.id == trackId) return entry;
    }
    return null;
  }

  Future<bool> isDisliked(String artist) async {
    final all = await getHistory();
    return all.any((e) =>
        e.artist.toLowerCase() == artist.toLowerCase() && e.disliked);
  }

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
    final all = List<PlayHistoryEntry>.from(await getHistory());
    final key = '$source|$trackId';
    final percent = listenPercent.clamp(0.0, 100.0);
    final skippedEarly = percent <= kDislikeThresholdPercent;
    final completedListen = percent >= kListenThresholdPercent;

    final index = all.indexWhere((e) => e.key == key);
    if (index >= 0) {
      final old = all[index];
      all[index] = PlayHistoryEntry(
        id: old.id,
        source: old.source,
        title: title.trim().isEmpty ? old.title : title,
        artist: artist.trim().isEmpty ? old.artist : artist,
        artworkUrl: artworkUrl ?? old.artworkUrl,
        durationSeconds: durationSeconds > 0 ? durationSeconds : old.durationSeconds,
        playCount: old.playCount + (completedListen ? 1 : 0),
        lastPlayed: DateTime.now(),
        completedPlay: completedPlay,
        disliked: skippedEarly ? true : old.disliked,
        listenPercent: percent,
      );
    } else {
      all.add(PlayHistoryEntry(
        id: trackId,
        source: source,
        title: title,
        artist: artist,
        artworkUrl: artworkUrl,
        durationSeconds: durationSeconds,
        playCount: completedListen ? 1 : 0,
        lastPlayed: DateTime.now(),
        completedPlay: completedPlay,
        disliked: skippedEarly,
        listenPercent: percent,
      ));
    }

    all.sort((a, b) => b.lastPlayed.compareTo(a.lastPlayed));
    _cache = List.unmodifiable(all);
    await _enqueueWrite(() async {
      final prefs = await _prefs;
      await prefs.setStringList(
        kHistoryKey,
        all.map((e) => jsonEncode(e.toJson())).toList(),
      );
    });
  }

  List<String> get recentSearches => List.unmodifiable(_recentSearches);

  Future<void> addRecentSearch(String query) async {
    final term = query.trim();
    if (term.isEmpty) return;
    _recentSearches = [
      term,
      ..._recentSearches.where((s) => s.toLowerCase() != term.toLowerCase()),
    ].take(12).toList();
    await _enqueueWrite(() async {
      final prefs = await _prefs;
      await prefs.setStringList(kRecentSearchesKey, _recentSearches);
    });
  }

  Future<void> removeRecentSearch(String query) async {
    _recentSearches =
        _recentSearches.where((s) => s.toLowerCase() != query.toLowerCase()).toList();
    await _enqueueWrite(() async {
      final prefs = await _prefs;
      await prefs.setStringList(kRecentSearchesKey, _recentSearches);
    });
  }

  Future<void> clearHistory() async {
    _cache = const <PlayHistoryEntry>[];
    await _enqueueWrite(() async {
      final prefs = await _prefs;
      await prefs.remove(kHistoryKey);
    });
  }

  Future<void> _enqueueWrite(Future<void> Function() write) async {
    final next = _writeChain.then((_) => write()).catchError((_) {});
    _writeChain = next;
    await next;
  }
}
