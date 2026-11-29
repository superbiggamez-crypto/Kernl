import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kernl/models/track.dart';
import 'package:kernl/services/extractor_service.dart';

Track _track([String id = 'abc123']) => Track(
      id: id,
      source: 'youtube',
      title: 'Song',
      artist: 'Artist',
      duration: const Duration(minutes: 3),
    );

void main() {
  group('assertNotDirectYouTube', () {
    test('rejects YouTube and direct CDN hosts, including subdomains', () {
      for (final url in <String>[
        'https://www.youtube.com/watch?v=abc123',
        'https://youtu.be/abc123',
        'https://music.youtube.com/watch?v=abc123',
        'https://r5---sn-abc.googlevideo.com/videoplayback?expire=1',
        'https://i.ytimg.com/vi/abc/hqdefault.jpg',
        'https://a-v2.sndcdn.com/audio/xyz.mp3',
        'https://soundcloud.com/artist/song',
      ]) {
        expect(
          () => assertNotDirectYouTube(Uri.parse(url)),
          throwsA(isA<DirectStreamException>()),
          reason: url,
        );
      }
    });

    test('accepts proxy hosts even when the path mentions YouTube', () {
      for (final url in <String>[
        'https://inv.nadeko.net/latest_version?id=abc&local=true',
        'https://pipedapi.kavin.rocks/stream/abc',
        'https://cobaltapi.cjs.nz/audio/abc.mp3',
        'https://cobalt.tools/download/abc.mp3',
      ]) {
        expect(() => assertNotDirectYouTube(Uri.parse(url)), returnsNormally,
            reason: url);
      }
    });
  });

  group('cobalt API contract', () {
    final requests = <http.Request>[];
    late ExtractorService extractor;
    late MockClient client;

    setUp(() {
      requests.clear();
      client = MockClient((request) async {
        requests.add(request);
        if (request.method == 'POST') {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'url': 'https://cobaltapi.cjs.nz/audio/abc123.mp3',
            }),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        }
        return http.Response('', 500); // background stream probe
      });
      extractor = ExtractorService(client: client);
    });

    tearDown(() {
      extractor.dispose();
      client.close();
    });

    test('payload contains exactly the audio/proxy options', () {
      expect(
        buildCobaltPayload('https://www.youtube.com/watch?v=abc123'),
        equals(<String, dynamic>{
          'url': 'https://www.youtube.com/watch?v=abc123',
          'downloadMode': 'audio',
          'audioFormat': 'mp3',
          'alwaysProxy': true,
        }),
      );
    });

    test('POSTs to the server root, not /api/v1/stream', () async {
      final url = await extractor.resolveCobaltStream(
        'https://cobaltapi.cjs.nz/',
        _track(),
      );

      expect(url, 'https://cobaltapi.cjs.nz/audio/abc123.mp3');
      final post = requests.firstWhere((r) => r.method == 'POST');
      expect(post.url.path, '/');
      expect(post.url.toString(), 'https://cobaltapi.cjs.nz/');
      expect(post.headers['accept'], 'application/json');
      expect(jsonDecode(post.body), equals(buildCobaltPayload(
            'https://www.youtube.com/watch?v=abc123',
          )));
    });

    test('rejects a redirect to a non-cobalt host without following it',
        () async {
      client.close();
      final redirectRequests = <http.Request>[];
      final redirectClient = MockClient((request) async {
        redirectRequests.add(request);
        return http.Response(
          '',
          302,
          headers: <String, String>{
            'location': 'https://r5---sn-abc.googlevideo.com/videoplayback',
          },
        );
      });
      final service = ExtractorService(client: redirectClient);
      addTearDown(() {
        service.dispose();
        redirectClient.close();
      });

      await expectLater(
        service.resolveCobaltStream('https://cobaltapi.cjs.nz', _track()),
        throwsA(
          isA<ExtractionException>().having(
            (e) => e.message,
            'message',
            contains('non-cobalt host'),
          ),
        ),
      );
      expect(redirectRequests, hasLength(1));
    });

    test('rejects a direct CDN URL returned in a cobalt response', () async {
      client.close();
      final directClient = MockClient((request) async {
        if (request.method == 'POST') {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'url': 'https://r5---sn-abc.googlevideo.com/videoplayback',
            }),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        }
        return http.Response('', 500);
      });
      final service = ExtractorService(client: directClient);
      addTearDown(() {
        service.dispose();
        directClient.close();
      });

      await expectLater(
        service.resolveCobaltStream('https://cobaltapi.cjs.nz', _track()),
        throwsA(isA<DirectStreamException>()),
      );
    });

    test('rotates seeds and excludes auth-required servers', () async {
      client.close();
      final seen = <String>[];
      final rotatingClient = MockClient((request) async {
        if (request.method != 'POST') return http.Response('', 500);
        seen.add(request.url.host);
        if (request.url.host == 'cobaltapi.cjs.nz') {
          return http.Response('{"error":"unauthorized"}', 401);
        }
        return http.Response(
          jsonEncode(<String, dynamic>{
            'url': 'https://${request.url.host}/audio/abc123.mp3',
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      final service = ExtractorService(client: rotatingClient);
      addTearDown(() {
        service.dispose();
        rotatingClient.close();
      });

      final first = await service.resolveCobaltRotating(_track('one'));
      expect(first.url, isNotEmpty);
      expect(first.resolver, isNot(contains('cobaltapi.cjs.nz')));
      expect(service.excludedCobaltServers, contains('https://cobaltapi.cjs.nz'));

      await service.resolveCobaltRotating(_track('two'));
      expect(seen.count('cobaltapi.cjs.nz'), 1);
    });
  });
}

extension on List<String> {
  int count(String value) => where((item) => item == value).length;
}
