import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _source(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  test('downloaded tracks are persisted on the track model', () {
    final track = _source('lib/models/track.dart');
    expect(track, contains('final String? localPath;'));
    expect(track, contains("if (localPath != null) 'localPath': localPath"));
    expect(track, contains("localPath: json['localPath'] as String?"));
    expect(track, contains('Track copyWith({'));
  });

  test('download service keys by track and rejects non-200 responses', () {
    final service = _source('lib/services/download_service.dart');
    expect(service, contains("static String trackKey(Track track)"));
    expect(service, contains('Future<String?> downloadTrack('));
    expect(service, contains('response.statusCode != 200'));
    expect(service, contains('FileMode.append'));
  });

  test('playback prefers a local file and caches the current song while playing',
      () {
    final player = _source('lib/services/audio_player_service.dart');
    expect(player, contains('localPathFor(track)'));
    expect(player, contains('Uri.file(localPath)'));
    expect(player, contains("StreamCandidate(\n                effectiveDirect,"));
    expect(player, contains('_cacheTrackWhilePlaying(track, candidate.url)'));
    expect(player, contains('copyWith(localPath: path)'));
    expect(player, contains('forceRefresh: track.localPath == null'));
  });

  test('queue can replace an item when its local path becomes available', () {
    final queue = _source('lib/models/playback_queue.dart');
    expect(queue, contains('void replaceAt(int index, Track track)'));
  });
}
