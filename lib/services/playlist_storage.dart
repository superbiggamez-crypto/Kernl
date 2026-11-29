import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../models/playlist.dart';
import '../models/track.dart';

/// JSON-file storage for playlists and playlist tracks.
///
/// Kept intentionally dependency-free (no sqflite) so Codemagic iOS builds
/// work without Xcode migration steps. Files live in the app documents
/// directory and survive app updates.
class PlaylistStorage extends ChangeNotifier {
  PlaylistStorage._();

  @visibleForTesting
  PlaylistStorage.forTesting(Directory directory) {
    _dirFuture = Future<Directory>.value(directory);
  }

  static final PlaylistStorage instance = PlaylistStorage._();

  static const String _playlistsFile = 'playlists.json';
  static const String _tracksFile = 'playlist_tracks.json';
  static const String likedSongsId = '__kernl_liked_songs__';

  Future<Directory>? _dirFuture;
  Future<void>? _loadFuture;
  List<Playlist> _playlists = <Playlist>[];
  List<PlaylistTrack> _tracks = <PlaylistTrack>[];

  Future<Directory> get _dir =>
      _dirFuture ??= getApplicationDocumentsDirectory();

  Future<File> _playlistsFilePath() async {
    final dir = await _dir;
    return File(path.join(dir.path, _playlistsFile));
  }

  Future<File> _tracksFilePath() async {
    final dir = await _dir;
    return File(path.join(dir.path, _tracksFile));
  }

  Future<void> _ensureLoaded() => _loadFuture ??= _load();

  Future<void> _load() async {
    try {
      final pl = await _playlistsFilePath();
      if (await pl.exists()) {
        final raw = await pl.readAsString();
        final list = jsonDecode(raw) as List<dynamic>;
        _playlists = list
            .map((e) => Playlist.fromJson(e as Map<String, dynamic>))
            .toList();
      }
    } catch (_) {
      _playlists = <Playlist>[];
    }

    try {
      final tr = await _tracksFilePath();
      if (await tr.exists()) {
        final raw = await tr.readAsString();
        final list = jsonDecode(raw) as List<dynamic>;
        _tracks = list
            .map((e) => PlaylistTrack.fromJson(e as Map<String, dynamic>))
            .toList();
      }
    } catch (_) {
      _tracks = <PlaylistTrack>[];
    }
  }

  Future<void> _savePlaylists() async {
    final file = await _playlistsFilePath();
    await file.writeAsString(
      jsonEncode(_playlists.map((e) => e.toJson()).toList(growable: false)),
    );
  }

  Future<void> _saveTracks() async {
    final file = await _tracksFilePath();
    await file.writeAsString(
      jsonEncode(_tracks.map((e) => e.toJson()).toList(growable: false)),
    );
  }

  //--------------------------------------------------------------------------
  // Playlists
  //--------------------------------------------------------------------------

  List<Playlist> get playlists => List.unmodifiable(_playlists);

  Playlist? playlistById(String id) {
    try {
      return _playlists.firstWhere((p) => p.id == id);
    } on StateError {
      return null;
    }
  }

  Future<void> savePlaylist(Playlist playlist) async {
    await _ensureLoaded();
    final existing = _playlists.indexWhere((p) => p.id == playlist.id);
    if (existing >= 0) {
      _playlists[existing] = playlist;
    } else {
      _playlists.add(playlist);
    }
    await _savePlaylists();
    notifyListeners();
  }

  Future<void> deletePlaylist(String id) async {
    await _ensureLoaded();
    _playlists.removeWhere((p) => p.id == id);
    _tracks.removeWhere((t) => t.playlistId == id);
    await _savePlaylists();
    await _saveTracks();
    notifyListeners();
  }

  //--------------------------------------------------------------------------
  // Playlist tracks
  //--------------------------------------------------------------------------

  List<PlaylistTrack> tracksForPlaylist(String playlistId) {
    final result = _tracks.where((t) => t.playlistId == playlistId).toList()
      ..sort((a, b) => a.position.compareTo(b.position));
    return result;
  }

  Future<void> savePlaylistTracks(
      String playlistId, List<PlaylistTrack> tracks) async {
    await _ensureLoaded();
    _tracks.removeWhere((t) => t.playlistId == playlistId);
    _tracks.addAll(tracks);
    await _saveTracks();
    notifyListeners();
  }

  Future<void> appendPlaylistTracks(
      String playlistId, List<PlaylistTrack> tracks) async {
    await _ensureLoaded();
    final existing = tracksForPlaylist(playlistId);
    final nextPos = existing.isEmpty ? 0 : existing.last.position + 1;
    final withPos = <PlaylistTrack>[];
    for (var i = 0; i < tracks.length; i++) {
      withPos.add(tracks[i].copyWith(
        playlistId: playlistId,
        position: nextPos + i,
      ));
    }
    _tracks.addAll(withPos);
    await _saveTracks();
    notifyListeners();
  }

  Future<void> removePlaylistTrack(String playlistId, int position) async {
    await _ensureLoaded();
    _tracks.removeWhere(
        (t) => t.playlistId == playlistId && t.position == position);
    final remaining = tracksForPlaylist(playlistId);
    for (var i = 0; i < remaining.length; i++) {
      remaining[i] = remaining[i].copyWith(position: i);
    }
    _tracks.removeWhere((t) => t.playlistId == playlistId);
    _tracks.addAll(remaining);
    await _saveTracks();
    notifyListeners();
  }

  Future<bool> isLiked(Track track) async {
    await _ensureLoaded();
    return tracksForPlaylist(likedSongsId)
        .any((entry) => _sameTrack(entry.track, track));
  }

  Future<List<Track>> getLikedSongs() async {
    await _ensureLoaded();
    return tracksForPlaylist(likedSongsId)
        .map((entry) => entry.track)
        .toList(growable: false);
  }

  Future<void> setLiked(Track track, bool liked) async {
    await _ensureLoaded();
    final existing = tracksForPlaylist(likedSongsId);
    final trackIndex =
        existing.indexWhere((entry) => _sameTrack(entry.track, track));
    if ((trackIndex >= 0) == liked) return;

    final now = DateTime.now();
    final playlistIndex =
        _playlists.indexWhere((playlist) => playlist.id == likedSongsId);
    if (playlistIndex < 0 && liked) {
      _playlists.add(Playlist(
        id: likedSongsId,
        name: 'Liked Songs',
        coverUrl: track.artworkUrl,
        source: 'local',
        createdAt: now,
        updatedAt: now,
      ));
    } else if (playlistIndex >= 0) {
      final playlist = _playlists[playlistIndex];
      _playlists[playlistIndex] = Playlist(
        id: playlist.id,
        name: 'Liked Songs',
        coverUrl: playlist.coverUrl,
        sourceUrl: playlist.sourceUrl,
        source: playlist.source,
        owner: playlist.owner,
        createdAt: playlist.createdAt,
        updatedAt: now,
      );
    }

    if (liked) {
      _tracks.add(PlaylistTrack(
        playlistId: likedSongsId,
        position: existing.length,
        track: track,
      ));
    } else {
      _tracks.removeWhere((entry) =>
          entry.playlistId == likedSongsId && _sameTrack(entry.track, track));
      final remaining = tracksForPlaylist(likedSongsId);
      _tracks.removeWhere((entry) => entry.playlistId == likedSongsId);
      _tracks.addAll([
        for (var i = 0; i < remaining.length; i++)
          remaining[i].copyWith(position: i),
      ]);
    }

    await _savePlaylists();
    await _saveTracks();
    notifyListeners();
  }

  Future<void> clear() async {
    await _ensureLoaded();
    _playlists = <Playlist>[];
    _tracks = <PlaylistTrack>[];
    await _savePlaylists();
    await _saveTracks();
    notifyListeners();
  }

  bool _sameTrack(Track a, Track b) => a.source == b.source && a.id == b.id;
}

extension PlaylistTrackCopy on PlaylistTrack {
  PlaylistTrack copyWith({
    String? playlistId,
    int? position,
    Track? track,
    double? matchScore,
    String? originalTitle,
    String? originalArtist,
  }) {
    return PlaylistTrack(
      playlistId: playlistId ?? this.playlistId,
      position: position ?? this.position,
      track: track ?? this.track,
      matchScore: matchScore ?? this.matchScore,
      originalTitle: originalTitle ?? this.originalTitle,
      originalArtist: originalArtist ?? this.originalArtist,
    );
  }
}
