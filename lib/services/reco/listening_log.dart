import 'dart:convert';

import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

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

  /// Explicit "not interested" feedback. Such tracks are hard-excluded from
  /// recommendations even after the 7-day implicit skip window expires.
  final bool notInterested;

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
    this.notInterested = false,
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
        'notInterested': notInterested,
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
      notInterested: json['notInterested'] as bool? ?? false,
    );
  }
}

/// Storage contract for [ListeningLog]. The in-memory implementation is used
/// by unit tests; production uses [SqfliteListeningEventStore].
abstract class ListeningEventStore {
  Future<void> init();

  Future<List<ListeningEvent>> loadAll();

  Future<void> insert(ListeningEvent event);

  /// Deletes events whose timestamp is strictly before [cutoff].
  /// Returns the number of deleted rows.
  Future<int> deleteBefore(DateTime cutoff);

  Future<void> clear();
}

/// Deterministic, dependency-free store for tests and previews.
class InMemoryListeningEventStore implements ListeningEventStore {
  final List<ListeningEvent> _events = <ListeningEvent>[];

  @override
  Future<void> init() async {}

  @override
  Future<List<ListeningEvent>> loadAll() async =>
      List<ListeningEvent>.from(_events);

  @override
  Future<void> insert(ListeningEvent event) async {
    _events.add(event);
  }

  @override
  Future<int> deleteBefore(DateTime cutoff) async {
    final before = _events.length;
    _events.removeWhere((e) => e.lastPlayed.isBefore(cutoff));
    return before - _events.length;
  }

  @override
  Future<void> clear() async {
    _events.clear();
  }
}

/// SQLite-backed event store. Events are append-only and indexed by time and
/// track; there is no 5,000-event cap any more, only the 12-month retention
/// window enforced by [ListeningLog.compactOldEvents].
class SqfliteListeningEventStore implements ListeningEventStore {
  SqfliteListeningEventStore({
    this.databaseName = 'kernl_listening_events.db',
    this.databasesPath,
    DatabaseFactory? databaseFactory,
  }) : _factory = databaseFactory;

  static const String tableName = 'listening_events';
  static const int schemaVersion = 1;

  final String databaseName;
  final String? databasesPath;
  final DatabaseFactory? _factory;

  Database? _db;
  Future<Database>? _opening;

  @override
  Future<void> init() async {
    final db = await _open();
    // Idempotent: covers databases created by an earlier build of the schema.
    await _createIndexes(db);
  }

  Future<Database> _open() {
    final db = _db;
    if (db != null) return Future<Database>.value(db);
    return _opening ??= _openDatabase();
  }

  Future<Database> _openDatabase() async {
    final directory = databasesPath ?? await getDatabasesPath();
    final factory = _factory ?? databaseFactory;
    final db = await factory.openDatabase(
      path.join(directory, databaseName),
      options: OpenDatabaseOptions(
        version: schemaVersion,
        onCreate: (database, _) async => _createSchema(database),
        onUpgrade: (database, _, __) async => _createSchema(database),
      ),
    );
    _db = db;
    return db;
  }

  static Future<void> _createSchema(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $tableName (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        track_id TEXT NOT NULL,
        source TEXT NOT NULL,
        title TEXT NOT NULL,
        artist TEXT NOT NULL,
        listen_percent REAL NOT NULL,
        completed_play INTEGER NOT NULL,
        last_played INTEGER NOT NULL,
        surface TEXT NOT NULL,
        skipped_early INTEGER NOT NULL,
        replayed INTEGER NOT NULL,
        added_to_playlist INTEGER NOT NULL,
        not_interested INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await _createIndexes(db);
  }

  static Future<void> _createIndexes(Database db) async {
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_listening_events_last_played '
      'ON $tableName (last_played DESC)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_listening_events_track '
      'ON $tableName (track_id, source, last_played DESC)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_listening_events_artist '
      'ON $tableName (artist, last_played DESC)',
    );
  }

  static Map<String, dynamic> _toRow(ListeningEvent event) => <String, dynamic>{
        'track_id': event.trackId,
        'source': event.source,
        'title': event.title,
        'artist': event.artist,
        'listen_percent': event.listenPercent,
        'completed_play': event.completedPlay ? 1 : 0,
        'last_played': event.lastPlayed.millisecondsSinceEpoch,
        'surface': event.surface,
        'skipped_early': event.skippedEarly ? 1 : 0,
        'replayed': event.replayed ? 1 : 0,
        'added_to_playlist': event.addedToPlaylist ? 1 : 0,
        'not_interested': event.notInterested ? 1 : 0,
      };

  static ListeningEvent _fromRow(Map<String, dynamic> row) => ListeningEvent(
        trackId: row['track_id'] as String? ?? '',
        source: row['source'] as String? ?? 'youtube',
        title: row['title'] as String? ?? 'Untitled',
        artist: row['artist'] as String? ?? 'Unknown artist',
        listenPercent: (row['listen_percent'] as num?)?.toDouble() ?? 0.0,
        completedPlay: (row['completed_play'] as int?) == 1,
        lastPlayed: DateTime.fromMillisecondsSinceEpoch(
          (row['last_played'] as num?)?.toInt() ?? 0,
        ),
        surface: row['surface'] as String? ?? 'search',
        skippedEarly: (row['skipped_early'] as int?) == 1,
        replayed: (row['replayed'] as int?) == 1,
        addedToPlaylist: (row['added_to_playlist'] as int?) == 1,
        notInterested: (row['not_interested'] as int?) == 1,
      );

  @override
  Future<List<ListeningEvent>> loadAll() async {
    final db = await _open();
    final rows = await db.query(tableName, orderBy: 'last_played DESC');
    return rows.map(_fromRow).toList();
  }

  @override
  Future<void> insert(ListeningEvent event) async {
    final db = await _open();
    await db.insert(tableName, _toRow(event));
  }

  @override
  Future<int> deleteBefore(DateTime cutoff) async {
    final db = await _open();
    return db.delete(
      tableName,
      where: 'last_played < ?',
      whereArgs: <dynamic>[cutoff.millisecondsSinceEpoch],
    );
  }

  @override
  Future<void> clear() async {
    final db = await _open();
    await db.delete(tableName);
  }

  Future<void> close() async {
    final db = _db;
    if (db != null && db.isOpen) await db.close();
    _db = null;
    _opening = null;
  }
}

/// Granularity used by [ListeningLog.dailyAggregates] and
/// [ListeningLog.weeklyAggregates].
enum ListeningAggregatePeriod { day, week }

/// A daily or weekly roll-up of listening events (all times are local).
class ListeningAggregate {
  final DateTime start;
  final DateTime end;
  final int plays;
  final int completedPlays;
  final int earlySkips;
  final int notInterested;
  final int uniqueTracks;
  final int uniqueArtists;
  final double averageListenPercent;
  final Map<String, int> topArtists;

  const ListeningAggregate({
    required this.start,
    required this.end,
    required this.plays,
    required this.completedPlays,
    required this.earlySkips,
    required this.notInterested,
    required this.uniqueTracks,
    required this.uniqueArtists,
    required this.averageListenPercent,
    this.topArtists = const <String, int>{},
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'start': start.toIso8601String(),
        'end': end.toIso8601String(),
        'plays': plays,
        'completedPlays': completedPlays,
        'earlySkips': earlySkips,
        'notInterested': notInterested,
        'uniqueTracks': uniqueTracks,
        'uniqueArtists': uniqueArtists,
        'averageListenPercent': averageListenPercent,
        'topArtists': topArtists,
      };
}

class _AggregateBucket {
  int plays = 0;
  int completed = 0;
  int skips = 0;
  int notInterested = 0;
  double percentSum = 0.0;
  final Set<String> tracks = <String>{};
  final Map<String, int> artists = <String, int>{};
}

/// Pure aggregation helper so the roll-up logic can be unit tested without a
/// database. [events] may be in any order.
List<ListeningAggregate> aggregateListeningEvents(
  List<ListeningEvent> events,
  ListeningAggregatePeriod period, {
  DateTime? now,
  int limit = 30,
}) {
  if (limit <= 0) return <ListeningAggregate>[];
  final buckets = <DateTime, _AggregateBucket>{};
  for (final event in events) {
    final start = period == ListeningAggregatePeriod.day
        ? DateTime(event.lastPlayed.year, event.lastPlayed.month,
            event.lastPlayed.day)
        : _startOfWeek(event.lastPlayed);
    final bucket = buckets.putIfAbsent(start, _AggregateBucket.new);
    bucket.plays++;
    bucket.percentSum += event.listenPercent;
    if (event.completedPlay) bucket.completed++;
    if (event.skippedEarly) bucket.skips++;
    if (event.notInterested) bucket.notInterested++;
    bucket.tracks.add('${event.source}|${event.trackId}');
    final artist = event.artist.trim().toLowerCase();
    bucket.artists[artist] = (bucket.artists[artist] ?? 0) + 1;
  }

  final reference = now ?? DateTime.now();
  final latestStart = period == ListeningAggregatePeriod.day
      ? DateTime(reference.year, reference.month, reference.day)
      : _startOfWeek(reference);
  final span = period == ListeningAggregatePeriod.day
      ? const Duration(days: 1)
      : const Duration(days: 7);
  final cutoff = latestStart.subtract(span * (limit - 1));
  final starts = buckets.keys.where((s) => !s.isBefore(cutoff)).toList()
    ..sort((a, b) => b.compareTo(a));

  return starts.take(limit).map((start) {
    final bucket = buckets[start]!;
    final top = bucket.artists.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return ListeningAggregate(
      start: start,
      end: start.add(span),
      plays: bucket.plays,
      completedPlays: bucket.completed,
      earlySkips: bucket.skips,
      notInterested: bucket.notInterested,
      uniqueTracks: bucket.tracks.length,
      uniqueArtists: bucket.artists.length,
      averageListenPercent:
          bucket.plays == 0 ? 0.0 : bucket.percentSum / bucket.plays,
      topArtists: Map<String, int>.fromEntries(top.take(3)),
    );
  }).toList();
}

DateTime _startOfWeek(DateTime value) {
  final day = DateTime(value.year, value.month, value.day);
  return day.subtract(Duration(days: day.weekday - 1));
}

/// Logs listening events for the recommendation engine.
///
/// Events are stored in SQLite (indexed by time and track), kept for 12
/// months, and exposed as an immutable, most-recent-first list. Tests can
/// inject an [InMemoryListeningEventStore] and a fixed clock via
/// [ListeningLog.withStore].
class ListeningLog {
  ListeningLog._({
    required ListeningEventStore store,
    DateTime Function()? clock,
    bool migrateLegacy = false,
  })  : _store = store,
        _clock = clock ?? DateTime.now,
        _migrateLegacy = migrateLegacy;

  /// Constructs an isolated log for tests (no platform channels).
  factory ListeningLog.withStore(
    ListeningEventStore store, {
    DateTime Function()? clock,
  }) =>
      ListeningLog._(store: store, clock: clock);

  static final ListeningLog instance = ListeningLog._(
    store: SqfliteListeningEventStore(),
    migrateLegacy: true,
  );

  /// Events older than this are removed from SQLite and memory.
  static const Duration retention = Duration(days: 365);

  /// Legacy SharedPreferences key, read once when the SQLite database is empty.
  static const String legacyPreferencesKey = 'kernl_listening_log';

  final ListeningEventStore _store;
  final DateTime Function() _clock;
  final bool _migrateLegacy;

  List<ListeningEvent> _events = <ListeningEvent>[];
  bool _loaded = false;
  Future<void>? _initializing;
  Future<void> _writeChain = Future<void>.value();

  /// Opens the database (once) and loads the retained events into memory.
  /// Safe to call repeatedly; [recordPlay] calls it automatically.
  Future<void> init() async {
    if (_loaded) return;
    final pending = _initializing;
    if (pending != null) return pending;
    final future = _load();
    _initializing = future;
    try {
      await future;
    } finally {
      _initializing = null;
    }
  }

  Future<void> _load() async {
    await _store.init();
    var loaded = await _store.loadAll();
    if (_migrateLegacy && loaded.isEmpty) {
      loaded = await _migrateLegacyEvents();
    }
    loaded.sort((a, b) => b.lastPlayed.compareTo(a.lastPlayed));
    _events = loaded;
    _loaded = true;
    await _compactInternal((_clock()).subtract(retention));
  }

  /// One-time import of the old SharedPreferences event list. Failures are
  /// non-fatal: an unreadable legacy cache simply starts a fresh database.
  Future<List<ListeningEvent>> _migrateLegacyEvents() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getStringList(legacyPreferencesKey) ?? const <String>[];
      final events = <ListeningEvent>[];
      for (final value in raw) {
        try {
          events.add(
            ListeningEvent.fromJson(jsonDecode(value) as Map<String, dynamic>),
          );
        } catch (_) {
          // Skip corrupt legacy entries.
        }
      }
      if (events.isEmpty) return <ListeningEvent>[];
      for (final event in events) {
        await _store.insert(event);
      }
      await prefs.remove(legacyPreferencesKey);
      return events;
    } catch (_) {
      return <ListeningEvent>[];
    }
  }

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
    bool notInterested = false,
    DateTime? playedAt,
  }) async {
    await init();
    final event = ListeningEvent(
      trackId: trackId,
      source: source,
      title: title,
      artist: artist,
      listenPercent: listenPercent,
      completedPlay: completedPlay,
      lastPlayed: playedAt ?? _clock(),
      skippedEarly: skippedEarly,
      replayed: replayed,
      addedToPlaylist: addedToPlaylist,
      surface: surface,
      notInterested: notInterested,
    );
    await _enqueueWrite(() async {
      await _store.insert(event);
      _events.add(event);
      _events.sort((a, b) => b.lastPlayed.compareTo(a.lastPlayed));
    });
  }

  /// Returns all retained listening events, most recent first.
  List<ListeningEvent> get events => List<ListeningEvent>.unmodifiable(_events);

  /// Returns events for a specific track, most recent first.
  List<ListeningEvent> eventsForTrack(String trackId, String source) => _events
      .where((e) => e.trackId == trackId && e.source == source)
      .toList();

  /// Removes events older than 12 months. Returns the number removed.
  Future<int> compactOldEvents({DateTime? now}) async {
    await init();
    return _compactInternal((now ?? _clock()).subtract(retention));
  }

  Future<int> _compactInternal(DateTime cutoff) async {
    final removed = await _store.deleteBefore(cutoff);
    if (removed > 0) {
      _events.removeWhere((e) => e.lastPlayed.isBefore(cutoff));
    }
    return removed;
  }

  Future<List<ListeningAggregate>> dailyAggregates({
    DateTime? now,
    int limit = 30,
  }) async {
    await init();
    return aggregateListeningEvents(
      _events,
      ListeningAggregatePeriod.day,
      now: now,
      limit: limit,
    );
  }

  Future<List<ListeningAggregate>> weeklyAggregates({
    DateTime? now,
    int limit = 12,
  }) async {
    await init();
    return aggregateListeningEvents(
      _events,
      ListeningAggregatePeriod.week,
      now: now,
      limit: limit,
    );
  }

  /// Clears all persisted events (used by privacy/settings flows and tests).
  Future<void> clear() async {
    await init();
    await _enqueueWrite(() async {
      await _store.clear();
      _events = <ListeningEvent>[];
    });
  }

  Future<void> _enqueueWrite(Future<void> Function() write) async {
    final next = _writeChain.then((_) => write()).catchError((Object _) {});
    _writeChain = next;
    await next;
  }
}

/// Legacy getter for compatibility.
ListeningLog get listeningLog => ListeningLog.instance;
