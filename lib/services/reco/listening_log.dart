import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A single listening event recorded when a track is played or skipped.
class ListeningEvent {
  final String trackId;
  final String source; // 'youtube', 'soundcloud', etc.
  final String title;
  final String artist;
  final double listenPercent; // 0-100
  final bool completedPlay; // true if listened to >= 80%
  final DateTime lastPlayed;
  final String surface; // 'search', 'library', 'queue', 'for-you', etc.
  final bool skippedEarly; // skipped < 30s
  final bool replayed; // played again within same session
  final bool addedToPlaylist; // added to a playlist or queue

  ListeningEvent({
    required this.trackId,
    required this.source,
    required this.title,
    required this.artist,
    required this.listenPercent,
    required this.completedPlay,
    required this.lastPlayed,
    this.skippedEarly = false,
    this.replayed = false,
    this.addedToPlaylist = false,
    this.surface = 'search',
  });

  Map<String, dynamic> toJson() => {
    'id': trackId,
    'source': source,
    'title': title,
    'artist': artist,
    'listenPercent': listenPercent,
    'completedPlay': completedPlay,
    'lastPlayed': lastPlayed.toIso8601String(),
    'skippedEarly': skippedEarly,
    'replayed': replayed,
    'addedToPlaylist': addedToPlaylist,
    'surface': surface,
  };

  factory ListeningEvent.fromJson(Map<String, dynamic> json) {
    return ListeningEvent(
      trackId: json['id'] as String? ?? '',
      source: json['source'] as String? ?? 'youtube',
      title: json['title'] as String? ?? 'Untitled',
      artist: json['artist'] as String? ?? 'Unknown artist',
      listenPercent: (json['listenPercent'] as num?)?.toDouble() ?? 0.0,
      completedPlay: json['completedPlay'] as bool? ?? false,
      lastPlayed: DateTime.tryParse(json['lastPlayed'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      skippedEarly: json['skippedEarly'] as bool? ?? false,
      replayed: json['replayed'] as bool? ?? false,
      addedToPlaylist: json['addedToPlaylist'] as bool? ?? false,
      surface: json['surface'] as String? ?? 'search',
    );
  }
}

/// Logs listening events for the recommendation engine.
/// Events are persisted to SharedPreferences and used by the recommender
/// to compute taste profiles and candidate rankings.
class ListeningLog {
  ListeningLog._();
  static final ListeningLog instance = ListeningLog._();

  static const _maxEvents = 5000;
  static const _listenKey = 'kernl_listening_log';

  List<ListeningEvent> _events = <ListeningEvent>[];
  bool _loaded = false;

  Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  /// Records a play event for a track.
  Future<void> recordPlay({
    required String trackId,
    required String source,
    required String title,
    required String artist,
    required double listenPercent,
    required bool completedPlay,
    required String surface,
    bool skippedEarly = false,
    bool replayed = false,
    bool addedToPlaylist = false,
  }) async {
    await _ensureLoaded();
    final now = DateTime.now();
    final event = ListeningEvent(
      trackId: trackId,
      source: source,
      title: title,
      artist: artist,
      listenPercent: listenPercent,
      completedPlay: completedPlay,
      lastPlayed: now,
      skippedEarly: skippedEarly,
      replayed: replayed,
      addedToPlaylist: addedToPlaylist,
      surface: surface,
    );
    _events.add(event);
    if (_events.length > _maxEvents) {
      _events.removeRange(0, _events.length - _maxEvents);
    }
    await _persist();
  }

  /// Returns all listening events, most recent first.
  List<ListeningEvent> get events {
    return List.unmodifiable(_events);
  }

  /// Returns events for a specific track, most recent first.
  List<ListeningEvent> eventsForTrack(String trackId, String source) {
    return _events
        .where((e) => e.trackId == trackId && e.source == source)
        .toList();
  }

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    final prefs = await _prefs;
    final strings = prefs.getStringList(_listenKey) ?? const <String>[];
    _events = strings
        .map((raw) {
          try {
            return ListeningEvent.fromJson(jsonDecode(raw) as Map<String, dynamic>);
          } catch (_) {
            return null;
          }
        })
        .whereType<ListeningEvent>()
        .toList();
    _loaded = true;
  }

  Future<void> _persist() async {
    final prefs = await _prefs;
    await prefs.setStringList(
      _listenKey,
      _events.map((e) => jsonEncode(e.toJson())).toList(),
    );
  }
}

/// Legacy getter for compatibility.
ListeningLog get listeningLog => ListeningLog.instance;
