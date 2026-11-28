import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../models/playlist.dart';
import '../models/track.dart';

/// JSON-file storage for playlists and playlist tracks.
///
/// Kept intentionally dependency-free (no sqflite) so Codemagic iOS builds
/// work without Xcode migration steps. Files live in the app documents
/// directory and survive app updates.
class PlaylistStorage {
  PlaylistStorage._();
  static final PlaylistStorage instance = PlaylistStorage._();

  static const String _playlistsFile = 'playlists.json';
  static const String _tracksFile = 'playlist_tracks.json';

  Future<Directory>? _dirFuture;
  bool _loaded = false;
  List<Playlist> _playlists = <Playlist>[];
  List<PlaylistTrack> _tracks = <PlaylistTrack>[];

  Future<Directory> get _dir => _dirFuture ??= getApplicationDocumentsDirectory();

  Future<File> _playlistsFilePath() async {
    final dir = await _dir;
    return File(path.join(dir.path, _playlistsFile));
  }

  Future<File> _tracksFilePath() async {
    final dir = await _dir;
    return File(path.join(dir.path, _tracksFile));
  }

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;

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
    await file.writeAsString(jsonEncode(_playlists.map((e) => e.toJson())));
  }

  Future<void> _saveTracks() async {
    final file = await _tracksFilePath();
    await file.writeAsString(jsonEncode(_tracks.map((e) => e.toJson())));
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
  }

  Future<void> deletePlaylist(String id) async {
    await _ensureLoaded();
    _playlists.removeWhere((p) => p.id == id);
    _tracks.removeWhere((t) => t.playlistId == id);
    await _savePlaylists();
    await _saveTracks();
  }

  //--------------------------------------------------------------------------
  // Playlist tracks
  //--------------------------------------------------------------------------

  List<PlaylistTrack> tracksForPlaylist(String playlistId) {
    final result = _tracks
        .where((t) => t.playlistId == playlistId)
        .toList()
      ..sort((a, b) => a.position.compareTo(b.position));
    return result;
  }

  Future<void> savePlaylistTracks(String playlistId,
      List<PlaylistTrack> tracks) async {
    await _ensureLoaded();
    _tracks.removeWhere((t) => t.playlistId == playlistId);
    _tracks.addAll(tracks);
    await _saveTracks();
  }

  Future<void> appendPlaylistTracks(String playlistId,
      List<PlaylistTrack> tracks) async {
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
  }

  Future<void> removePlaylistTrack(String playlistId, int position) async {
    await _ensureLoaded();
    _tracks.removeWhere((t) =>
        t.playlistId == playlistId && t.position == position);
    final remaining = tracksForPlaylist(playlistId);
    for (var i = 0; i < remaining.length; i++) {
      remaining[i] = remaining[i].copyWith(position: i);
    }
    _tracks.removeWhere((t) => t.playlistId == playlistId);
    _tracks.addAll(remaining);
    await _saveTracks();
  }

  Future<void> clear() async {
    _playlists = <Playlist>[];
    _tracks = <PlaylistTrack>[];
    await _savePlaylists();
    await _saveTracks();
  }
}

extension _PlaylistTrackCopy on PlaylistTrack {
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
