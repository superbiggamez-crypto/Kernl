import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:kernl/services/dj/dj_config.dart';
import 'package:kernl/services/dj/dj_secret_service.dart';
import 'package:kernl/services/dj/nim_client.dart';
import 'support/fake_http_client.dart';

class _FakeSecrets extends DjSecretService {
  @override
  bool get hasKey => true;

  @override
  String? get effectiveKey => 'unit-test-key';

  @override
  Future<void> load() async {}
}

String _turn({
  String? content,
  List<Map<String, dynamic>> toolCalls = const [],
}) =>
    jsonEncode({
      'choices': [
        {
          'message': {
            'content': content,
            'tool_calls': toolCalls,
          },
        }
      ],
      'usage': {'total_tokens': 12},
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('posts exact NIM endpoint and model parameters', () async {
    final fake = FakeHttpClient([http.Response(_turn(content: 'OK'), 200)]);
    final client = NimClient(
      client: fake,
      secrets: _FakeSecrets(),
      config: DjConfig(),
      sleep: (_) async {},
    );

    final turn = await client.sendTurn(
      messages: [
        {'role': 'system', 'content': 'test'},
      ],
    );

    expect(turn?.content, 'OK');
    expect(fake.requests, hasLength(1));
    final request = fake.requests.first;
    expect(request.url.toString(), NimClient.endpoint);
    expect(request.headers['Authorization'], 'Bearer unit-test-key');
    expect(request.json['model'], DjConfig.defaultModelId);
    expect(request.json['temperature'], 1.0);
    expect(request.json['top_p'], 0.95);
    expect(request.json['max_tokens'], 700);
    expect(request.json['tools'], hasLength(8));
  });

  test('tool loop executes one tool per turn and stops at final reply',
      () async {
    final fake = FakeHttpClient([
      http.Response(
        _turn(toolCalls: [
          {
            'id': 'call_1',
            'type': 'function',
            'function': {
              'name': 'reply',
              'arguments': jsonEncode({'text': 'Sure thing'}),
            },
          }
        ]),
        200,
      ),
      http.Response(_turn(content: 'Sure thing'), 200),
    ]);
    final client = NimClient(
      client: fake,
      secrets: _FakeSecrets(),
      config: DjConfig(),
      sleep: (_) async {},
    );

    final executed = <String>[];
    final result = await client.runToolLoop(
      messages: [
        {'role': 'system', 'content': 'test'},
      ],
      executeTool: (call) async {
        executed.add(call.name);
        return {'ok': true};
      },
    );

    expect(executed, ['reply']);
    expect(result.finalText, 'Sure thing');
    expect(result.fellBack, isFalse);
    expect(fake.requests, hasLength(2));
    final second = fake.requests.last.json;
    expect(second['messages'], contains(containsPair('role', 'tool')));
  });

  test('retries malformed JSON once', () async {
    final fake = FakeHttpClient([
      http.Response('{not json', 200),
      http.Response(_turn(content: 'Recovered'), 200),
    ]);
    final client = NimClient(
      client: fake,
      secrets: _FakeSecrets(),
      config: DjConfig(),
      sleep: (_) async {},
    );

    final turn = await client.sendTurn(
      messages: [
        {'role': 'user', 'content': 'hello'},
      ],
    );

    expect(turn?.content, 'Recovered');
    expect(fake.requests, hasLength(2));
  });

  test('backs off on 429 before retrying', () async {
    final fake = FakeHttpClient([
      http.Response('rate limited', 429),
      http.Response(_turn(content: 'OK'), 200),
    ]);
    final delays = <Duration>[];
    final client = NimClient(
      client: fake,
      secrets: _FakeSecrets(),
      config: DjConfig(),
      sleep: (d) async => delays.add(d),
    );

    final turn = await client.sendTurn(
      messages: [
        {'role': 'user', 'content': 'hello'},
      ],
    );

    expect(turn?.content, 'OK');
    expect(delays, [const Duration(seconds: 5)]);
  });

  test('diagnostics redacts Authorization values', () {
    const raw = 'POST failed Authorization: Bearer secret-value';
    expect(DjSecretService.redact(raw), contains('[REDACTED]'));
    expect(DjSecretService.redact(raw), isNot(contains('secret-value')));
  });
}
