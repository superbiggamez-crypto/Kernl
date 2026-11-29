import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kernl/models/playlist.dart';
import 'package:kernl/models/track.dart';
import 'package:kernl/services/playlist_storage.dart';

Track _track(String id) => Track(
      id: id,
      source: 'youtube',
      title: 'Song $id',
      artist: 'Artist $id',
      duration: Duration.zero,
    );

void main() {
  late Directory directory;
  late PlaylistStorage storage;
  final additionalStores = <PlaylistStorage>[];

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('kernl-playlist-test-');
    storage = PlaylistStorage.forTesting(directory);
  });

  tearDown(() async {
    storage.dispose();
    for (final store in additionalStores) {
      store.dispose();
    }
    additionalStores.clear();
    await directory.delete(recursive: true);
  });

  test('liked songs are unique, persistent, and removable', () async {
    final first = _track('first');
    final second = _track('second');

    await storage.setLiked(first, true);
    await storage.setLiked(first, true);
    await storage.setLiked(second, true);

    expect(await storage.isLiked(first), isTrue);
    expect(await storage.getLikedSongs(), [first, second]);

    final reloaded = PlaylistStorage.forTesting(directory);
    additionalStores.add(reloaded);
    expect(await reloaded.getLikedSongs(), [first, second]);

    await reloaded.setLiked(first, false);
    expect(await reloaded.isLiked(first), isFalse);
    expect(await reloaded.getLikedSongs(), [second]);
  });

  test('concurrent first reads wait for persisted data to load', () async {
    final track = _track('persisted');
    final now = DateTime.utc(2025);
    await File('${directory.path}${Platform.pathSeparator}playlists.json')
        .writeAsString(jsonEncode([
      Playlist(
        id: PlaylistStorage.likedSongsId,
        name: 'Liked Songs',
        createdAt: now,
        updatedAt: now,
      ).toJson(),
    ]));
    await File('${directory.path}${Platform.pathSeparator}playlist_tracks.json')
        .writeAsString(jsonEncode([
      PlaylistTrack(
        playlistId: PlaylistStorage.likedSongsId,
        position: 0,
        track: track,
      ).toJson(),
    ]));

    final songsFuture = storage.getLikedSongs();
    final isLikedFuture = storage.isLiked(track);

    expect(await songsFuture, [track]);
    expect(await isLikedFuture, isTrue);
  });
}
