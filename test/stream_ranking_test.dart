import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kernl/models/track.dart';
import 'package:kernl/services/extractor_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeSecrets implements ServerSecretStore {
  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String value) async {}

  @override
  Future<void> delete(String key) async {}
}

const _slowHost = 'slow.example.com';
const _fastHost = 'fast.example.com';

Track _track() => Track(
      id: 'abc123',
      source: 'youtube',
      title: 'Song',
      artist: 'Artist',
      duration: const Duration(minutes: 3),
    );

String _videoJson(String host) => '''
{
  "adaptiveFormats": [
    {
      "mimeType": "audio/mp4; codecs=\\"mp4a.40.2\\"",
      "url": "/audio/$host.m4a",
      "itag": 140,
      "bitrate": 128000
    }
  ]
}
''';

http.Response _streamResponse() => http.Response.bytes(
      <int>[1, 2, 3, 4],
      206,
      headers: <String, String>{'content-type': 'audio/mp4'},
    );

MockClient _client({required Duration slowDelay, bool fastFails = false}) =>
    MockClient((request) async {
      final host = request.url.host;
      if (request.url.path == '/api/v1/videos/abc123' &&
          (host == _slowHost || host == _fastHost)) {
        return http.Response(_videoJson(host), 200);
      }
      if (request.url.path == '/audio/$_slowHost.m4a') {
        await Future<void>.delayed(slowDelay);
        return _streamResponse();
      }
      if (request.url.path == '/audio/$_fastHost.m4a') {
        if (fastFails) return http.Response('error', 500);
        return _streamResponse();
      }
      return http.Response('unexpected ${request.url}', 500);
    });

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<ExtractorService> serviceWith(
    MockClient client, {
    List<String> hosts = const <String>[_slowHost, _fastHost],
  }) async {
    final extractor = ExtractorService(
      client: client,
      secretStore: _FakeSecrets(),
    );
    for (final host in hosts) {
      await extractor.addPersonalServer(
        PersonalServer(url: 'https://$host', type: 'invidious'),
        validate: false,
      );
    }
    return extractor;
  }

  test('fastest verified stream is moved to the first candidate', () async {
    final client = _client(slowDelay: const Duration(milliseconds: 180));
    final extractor = await serviceWith(client);
    addTearDown(() {
      extractor.dispose();
      client.close();
    });

    final candidates = await extractor.resolveStreamUrlCandidates(_track());

    expect(candidates, hasLength(2));
    expect(candidates.first.resolver, contains(_fastHost));
    expect(candidates.last.resolver, contains(_slowHost));
  });

  test('a failing stream sinks behind a working one', () async {
    final client = _client(
      slowDelay: Duration.zero,
      fastFails: true,
    );
    final extractor = await serviceWith(client);
    addTearDown(() {
      extractor.dispose();
      client.close();
    });

    final candidates = await extractor.resolveStreamUrlCandidates(_track());

    expect(candidates, hasLength(2));
    expect(candidates.first.resolver, contains(_slowHost));
    expect(candidates.last.resolver, contains(_fastHost));
  });

  test('AAC wins a near-tie against a cobalt MP3 stream', () async {
    final client = MockClient((request) async {
      final url = request.url.toString();
      if (url.contains('api.invidious.io/instances.json')) {
        return http.Response('[]', 200);
      }
      if (request.method == 'POST' && request.url.host == 'mp3.example.com') {
        return http.Response(
          '{"url":"https://mp3.example.com/tunnel"}',
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/api/v1/videos/abc123' &&
          request.url.host == _slowHost) {
        return http.Response(_videoJson(_slowHost), 200);
      }
      if (request.url.path == '/audio/$_slowHost.m4a' ||
          request.url.path == '/tunnel') {
        return _streamResponse();
      }
      return http.Response('unexpected $url', 500);
    });
    final extractor = ExtractorService(
      client: client,
      secretStore: _FakeSecrets(),
    );
    addTearDown(() {
      extractor.dispose();
      client.close();
    });
    await extractor.addPersonalServer(
      PersonalServer(url: 'https://$_slowHost', type: 'invidious'),
      validate: false,
    );
    await extractor.addPersonalServer(
      PersonalServer(url: 'https://mp3.example.com', type: 'cobalt'),
      validate: false,
    );

    final candidates = await extractor.resolveStreamUrlCandidates(_track());

    expect(candidates, hasLength(2));
    expect(candidates.first.resolver, contains(_slowHost));
    expect(candidates.first.prefersAac, isTrue);
    expect(candidates.last.prefersAac, isFalse);
  });

  test('verifyStreamUrl honours a custom timeout', () async {
    final client = MockClient((request) async {
      await Future<void>.delayed(const Duration(milliseconds: 120));
      return _streamResponse();
    });
    final extractor = ExtractorService(client: client);
    addTearDown(() {
      extractor.dispose();
      client.close();
    });

    await expectLater(
      extractor.verifyStreamUrl(
        'https://$_fastHost/audio/$_fastHost.m4a',
        'youtube',
        timeout: const Duration(milliseconds: 20),
      ),
      throwsA(isA<ExtractionException>()),
    );
  });
}
