import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';

import 'package:kernl/services/extractor_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('search is YouTube-only and ignores SoundCloud', () async {
    var soundCloudRequests = 0;
    final client = MockClient((request) async {
      final url = request.url.toString();
      if (url.contains('api.invidious.io/instances.json')) {
        return Response(
          jsonEncode([
            [
              'https://inv.test',
              {'uri': 'https://inv.test', 'api': true, 'type': 'https'}
            ]
          ]),
          200,
        );
      }
      if (url.contains('/api/v1/search')) {
        return Response(
          jsonEncode([
            {
              'videoId': 'vid1',
              'title': 'Test Song',
              'authorName': 'Test Artist',
              'lengthSeconds': 120,
            }
          ]),
          200,
        );
      }
      if (url.contains('api-v2.soundcloud.com/search/tracks')) {
        soundCloudRequests++;
        return Response(
          jsonEncode({
            'collection': [
              {
                'id': 42,
                'title': 'SoundCloud Song',
                'duration': 180000,
                'user': {'username': 'SC Artist'},
              }
            ]
          }),
          200,
        );
      }
      return Response('unexpected $url', 404);
    });

    final extractor = ExtractorService(client: client);
    extractor.soundCloudClientId = 'manual-test-id';
    addTearDown(extractor.dispose);

    final results = await extractor.search('test');
    expect(results, isNotEmpty);
    expect(
      results.map((track) => track.source).toSet(),
      equals(<String>{'youtube'}),
    );
    expect(soundCloudRequests, 0);
  });

  test('cancelling a search session stops stale requests', () async {
    final client = MockClient((request) async {
      final url = request.url.toString();
      if (url.contains('api.invidious.io/instances.json')) {
        return Response(
          jsonEncode([
            [
              'https://inv.test',
              {'uri': 'https://inv.test', 'api': true, 'type': 'https'}
            ]
          ]),
          200,
        );
      }
      if (url.contains('/api/v1/search')) {
        return Response(
          jsonEncode([
            {
              'videoId': 'vid2',
              'title': 'Cancelled Song',
              'authorName': 'Test Artist',
              'lengthSeconds': 120,
            }
          ]),
          200,
        );
      }
      return Response('unexpected $url', 404);
    });

    final extractor = ExtractorService(client: client);
    extractor.soundCloudClientId = 'manual-test-id';
    addTearDown(extractor.dispose);

    final session = extractor.beginSearch();
    final future = extractor.searchYouTubeMusic('cancel', session: session);
    session.cancel();
    await expectLater(future, throwsA(isA<Exception>()));
  });
}
