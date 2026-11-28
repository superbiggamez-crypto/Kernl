import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/history_entry.dart';

/// Fast, cached play history backed by SharedPreferences.
///
/// The first frame never waits on this service: callers read history when they
/// need it, and writes are serialised so two rapid skips cannot overwrite each
/// other.
class HistoryManager extends ChangeNotifier {
  HistoryManager._();
  static final HistoryManager instance = HistoryManager._();

  static const int _maxEntries = 500;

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
        entries.add(
            PlayHistoryEntry.fromJson(jsonDecode(raw) as Map<String, dynamic>));
      } catch (_) {
        // Ignore corrupt legacy entries instead of crashing the app.
      }
    }
    entries.sort((a, b) => b.lastPlayed.compareTo(a.lastPlayed));
    _cache = entries;
    _recentSearches =
        prefs.getStringList(kRecentSearchesKey) ?? const <String>[];
    notifyListeners();
    return List.unmodifiable(entries);
  }

  List<PlayHistoryEntry> get entries =>
      List.unmodifiable(_cache ?? const <PlayHistoryEntry>[]);
  bool get isLoaded => _cache != null;

  Future<PlayHistoryEntry?> entryFor(String trackId, {String? source}) async {
    final all = await getHistory();
    for (final entry in all) {
      if (entry.id == trackId && (source == null || entry.source == source)) {
        return entry;
      }
    }
    return null;
  }

  Future<bool> isDisliked(String artist) async {
    final all = await getHistory();
    return all.any(
        (e) => e.artist.toLowerCase() == artist.toLowerCase() && e.disliked);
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
    await _enqueueWrite(() async {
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
          durationSeconds:
              durationSeconds > 0 ? durationSeconds : old.durationSeconds,
          playCount: old.playCount + (completedListen ? 1 : 0),
          lastPlayed: DateTime.now(),
          completedPlay: completedPlay,
          disliked:
              skippedEarly ? true : (completedListen ? false : old.disliked),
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
      if (all.length > _maxEntries) all.removeRange(_maxEntries, all.length);
      _cache = List.unmodifiable(all);
      notifyListeners();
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
    await _enqueueWrite(() async {
      _recentSearches = [
        term,
        ..._recentSearches.where((s) => s.toLowerCase() != term.toLowerCase()),
      ].take(12).toList();
      notifyListeners();
      final prefs = await _prefs;
      await prefs.setStringList(kRecentSearchesKey, _recentSearches);
    });
  }

  Future<void> removeRecentSearch(String query) async {
    await _enqueueWrite(() async {
      _recentSearches = _recentSearches
          .where((s) => s.toLowerCase() != query.toLowerCase())
          .toList();
      notifyListeners();
      final prefs = await _prefs;
      await prefs.setStringList(kRecentSearchesKey, _recentSearches);
    });
  }

  Future<void> clearHistory() async {
    await _enqueueWrite(() async {
      _cache = const <PlayHistoryEntry>[];
      _recentSearches = <String>[];
      notifyListeners();
      final prefs = await _prefs;
      await prefs.remove(kHistoryKey);
      await prefs.remove(kRecentSearchesKey);
    });
  }

  Future<void> _enqueueWrite(Future<void> Function() write) async {
    final next = _writeChain.then((_) => write()).catchError((_) {});
    _writeChain = next;
    await next;
  }
}
