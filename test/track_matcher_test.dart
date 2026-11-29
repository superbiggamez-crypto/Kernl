import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kernl/models/track.dart';
import 'package:kernl/services/extractor_service.dart'
    show ExtractorService, SearchSession;
import 'package:kernl/services/import/import_models.dart';
import 'package:kernl/services/import/track_matcher.dart';

class _FakeExtractor extends ExtractorService {
  _FakeExtractor() : super(client: http.Client());

  @override
  Future<List<Track>> searchYouTubeMusic(
    String query, {
    SearchSession? session,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 1));
    return const [
      Track(
        id: 'candidate',
        source: 'youtube',
        title: 'Song',
        artist: 'Artist',
        duration: Duration(minutes: 3),
      ),
    ];
  }

  @override
  Future<List<Track>> searchSoundCloud(
    String query, {
    SearchSession? session,
  }) async =>
      const [];
}

void main() {
  test('duplicate imported songs keep their own result source', () async {
    final extractor = _FakeExtractor();
    final matcher = TrackMatcher(extractor);
    final tracks = List<ImportedTrack>.generate(
      4,
      (_) => ImportedTrack(title: 'Song', artists: ['Artist']),
    );

    try {
      final results = await matcher.matchAll(tracks);

      expect(results, hasLength(tracks.length));
      for (var i = 0; i < tracks.length; i++) {
        expect(identical(results[i].source, tracks[i]), isTrue);
        expect(results[i].match?.id, 'candidate');
      }
    } finally {
      extractor.dispose();
    }
  });
}
