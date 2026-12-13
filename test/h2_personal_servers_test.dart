import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kernl/models/track.dart';
import 'package:kernl/services/extractor_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeSecrets implements ServerSecretStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

const String _serverUrl = 'https://inv.example.com';

Track _track() => Track(
      id: 'abc123',
      source: 'youtube',
      title: 'Song',
      artist: 'Artist',
      duration: const Duration(minutes: 3),
    );

void main() {
  late FakeSecrets secrets;
  late MockClient client;
  late ExtractorService extractor;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    secrets = FakeSecrets();
    client = MockClient((request) async {
      final path = request.url.path;
      if (request.method == 'GET' && path == '/api/v1/instance') {
        return http.Response('{}', 200);
      }
      return http.Response('error', 500);
    });
    extractor = ExtractorService(
      client: client,
      secretStore: secrets,
      firstBusyRetryDelay: const Duration(milliseconds: 1),
      secondBusyRetryDelay: const Duration(milliseconds: 2),
      candidateResolveBudget: const Duration(milliseconds: 20),
    );
  });

  tearDown(() {
    extractor.dispose();
    client.close();
  });

  test('loads URL/type from SharedPreferences and key from Keychain', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'kernl_personal_servers': jsonEncode(<Map<String, dynamic>>[
        <String, dynamic>{'url': _serverUrl, 'type': 'invidious'},
      ]),
    });
    secrets.values['kernl.personal.server.api_key.'
        '${Uri.encodeComponent(_serverUrl)}'] = 'secret-token';

    await extractor.loadSettings();

    expect(extractor.personalServers, hasLength(1));
    expect(extractor.personalServers.single.url, _serverUrl);
    expect(extractor.personalServers.single.apiKey, 'secret-token');

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('kernl_personal_servers'), isNot(contains('secret')));
  });

  test('probes before saving and stores only metadata in SharedPreferences',
      () async {
    final added = await extractor.addPersonalServer(
      const PersonalServer(
        url: '$_serverUrl/', // trailing slash is normalized
        type: 'invidious',
        apiKey: 'my-api-key',
      ),
    );

    expect(added, isTrue);
    expect(extractor.personalServers.single.url, _serverUrl);
    expect(
      secrets.values['kernl.personal.server.api_key.'
          '${Uri.encodeComponent(_serverUrl)}'],
      'my-api-key',
    );

    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString('kernl_personal_servers')!;
    expect(stored, contains(_serverUrl));
    expect(stored, isNot(contains('my-api-key')));

    expect(
      await extractor.addPersonalServer(
        const PersonalServer(url: _serverUrl, type: 'invidious'),
      ),
      isFalse,
    );

    await extractor.removePersonalServer(_serverUrl);
    expect(extractor.personalServers, isEmpty);
    expect(secrets.values, isEmpty);
  });

  test('auth-required or unreachable probes are rejected and not saved',
      () async {
    client.close();
    final rejecting = MockClient((request) async {
      if (request.url.path == '/api/v1/instance' ||
          request.url.path.startsWith('/api/v1/search')) {
        return http.Response('{"error":"unauthorized"}', 401);
      }
      return http.Response('error', 500);
    });
    final service = ExtractorService(
      client: rejecting,
      secretStore: secrets,
      candidateResolveBudget: const Duration(milliseconds: 20),
    );
    addTearDown(() {
      service.dispose();
      rejecting.close();
    });

    await expectLater(
      service.addPersonalServer(
        const PersonalServer(url: _serverUrl, type: 'invidious'),
      ),
      throwsA(isA<ExtractionException>()),
    );
    expect(service.personalServers, isEmpty);
    expect(secrets.values, isEmpty);

    await expectLater(
      service.probePersonalServer(
        const PersonalServer(url: 'https://piped.example.com', type: 'piped'),
      ),
      throwsA(isA<ExtractionException>()),
    );
  });

  test('failed personal server cools down for at most 2 minutes but is kept',
      () async {
    await extractor.addPersonalServer(
      const PersonalServer(url: _serverUrl, type: 'invidious'),
      validate: false,
    );

    await expectLater(
      extractor.resolveStreamUrlCandidates(_track()),
      throwsA(isA<BusyServersException>()),
    );

    final until = extractor.personalServerCooldowns[_serverUrl];
    expect(until, isNotNull);
    expect(
      until!.difference(DateTime.now()).inMinutes,
      lessThanOrEqualTo(2),
    );
    expect(extractor.isPersonalServerCoolingDown(_serverUrl), isTrue);
    expect(extractor.personalServers.single.url, _serverUrl);
  });
}
