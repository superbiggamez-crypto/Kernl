import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'dj_config.dart';
import 'dj_prompts.dart';
import 'dj_secret_service.dart';

class NimToolCall {
  final String id;
  final String name;
  final Map<String, dynamic> arguments;

  const NimToolCall({
    required this.id,
    required this.name,
    required this.arguments,
  });
}

class NimTurn {
  final String? content;
  final List<NimToolCall> toolCalls;
  final Map<String, dynamic>? usage;

  NimTurn({
    this.content,
    this.toolCalls = const [],
    this.usage,
  });

  bool get hasToolCall => toolCalls.isNotEmpty;
}

class NimToolLoopResult {
  final String? finalText;
  final List<NimToolCall> toolCalls;
  final Map<String, dynamic>? usage;
  final bool fellBack;

  NimToolLoopResult({
    this.finalText,
    this.toolCalls = const [],
    this.usage,
    this.fellBack = false,
  });
}

/// Thin NVIDIA NIM chat-completions client.
///
/// The key is supplied in memory by [DjSecretService]; it is never logged or
/// persisted by this class.
class NimClient {
  NimClient({
    http.Client? client,
    DjSecretService? secrets,
    DjConfig? config,
    Future<void> Function(Duration)? sleep,
  })  : _client = client ?? http.Client(),
        _secrets = secrets ?? DjSecretService(),
        _config = config ?? DjConfig(),
        _sleep = sleep ?? Future.delayed;

  static const endpoint =
      'https://integrate.api.nvidia.com/v1/chat/completions';

  final http.Client _client;
  final DjSecretService _secrets;
  final DjConfig _config;
  final Future<void> Function(Duration) _sleep;

  bool get hasKey => _secrets.hasKey;

  Future<void> loadKey() => _secrets.load();

  Future<NimTurn?> sendTurn({
    required List<Map<String, dynamic>> messages,
    List<String>? forcedToolNames,
  }) async {
    final key = _secrets.effectiveKey;
    if (key == null || key.isEmpty) return null;

    final body = <String, dynamic>{
      'model': _config.modelId,
      'messages': messages,
      'temperature': 1.0,
      'top_p': 0.95,
      'max_tokens': 700,
      'tools': djTools(),
    };
    if (forcedToolNames != null && forcedToolNames.isNotEmpty) {
      body['tool_choice'] = {
        'type': 'function',
        'function': {'name': forcedToolNames.first},
      };
    } else {
      body['tool_choice'] = 'auto';
    }

    for (var attempt = 0; attempt < 4; attempt++) {
      late http.Response response;
      try {
        response = await _client
            .post(
              Uri.parse(endpoint),
              headers: {
                'Content-Type': 'application/json',
                'Accept': 'application/json',
                'Authorization': 'Bearer $key',
              },
              body: jsonEncode(body),
            )
            .timeout(const Duration(seconds: 15));
      } catch (_) {
        if (attempt >= 2) return null;
        await _sleep(_backoff(attempt));
        continue;
      }

      if (response.statusCode == 429 || response.statusCode >= 500) {
        if (attempt >= 2) return null;
        await _sleep(_backoff(attempt));
        continue;
      }
      if (response.statusCode != 200) return null;

      final parsed = await compute(parseNimResponse, response.body);
      if (parsed == null) {
        if (attempt >= 1) return null;
        messages.add({
          'role': 'user',
          'content':
              'The previous response was malformed JSON. Reply with valid JSON only.',
        });
        continue;
      }
      return _turnFromMap(parsed);
    }
    return null;
  }

  /// Runs a one-tool-per-turn loop, appending tool results and repeating until
  /// a final assistant message arrives or [maxRounds] is reached.
  Future<NimToolLoopResult> runToolLoop({
    required List<Map<String, dynamic>> messages,
    required Future<Map<String, dynamic>> Function(NimToolCall call) executeTool,
    int maxRounds = 5,
  }) async {
    final toolCalls = <NimToolCall>[];
    Map<String, dynamic>? usage;
    final working = List<Map<String, dynamic>>.from(messages);

    for (var round = 0; round < maxRounds; round++) {
      final turn = await sendTurn(messages: working);
      if (turn == null) {
        return NimToolLoopResult(
          toolCalls: toolCalls,
          usage: usage,
          fellBack: true,
        );
      }
      usage = turn.usage ?? usage;

      if (!turn.hasToolCall) {
        return NimToolLoopResult(
          finalText: turn.content,
          toolCalls: toolCalls,
          usage: usage,
        );
      }

      // Validation: one tool per assistant turn; ignore any extras.
      final call = turn.toolCalls.first;
      toolCalls.add(call);
      working.add({
        'role': 'assistant',
        'content': turn.content ?? '',
        'tool_calls': [
          {
            'id': call.id,
            'type': 'function',
            'function': {
              'name': call.name,
              'arguments': jsonEncode(call.arguments),
            },
          }
        ],
      });

      final result = await executeTool(call);
      working.add({
        'role': 'tool',
        'tool_call_id': call.id,
        'content': jsonEncode(result),
      });
    }

    return NimToolLoopResult(toolCalls: toolCalls, usage: usage, fellBack: true);
  }

  NimTurn _turnFromMap(Map<String, dynamic> data) {
    final content = data['content'] as String?;
    final rawCalls = data['tool_calls'] as List<dynamic>? ?? const [];
    final calls = <NimToolCall>[];
    for (final raw in rawCalls) {
      if (raw is! Map<String, dynamic>) continue;
      final name = raw['name'] as String? ?? '';
      if (name.isEmpty) continue;
      final args = raw['arguments'] as Map<String, dynamic>? ?? {};
      calls.add(NimToolCall(
        id: raw['id'] as String? ?? 'tool_${calls.length}',
        name: name,
        arguments: args,
      ));
    }
    return NimTurn(
      content: content,
      toolCalls: calls,
      usage: data['usage'] as Map<String, dynamic>?,
    );
  }

  Duration _backoff(int attempt) {
    const seconds = [5, 15, 60];
    return Duration(seconds: seconds[attempt.clamp(0, 2)]);
  }
}

/// Top-level so JSON decoding can run off the UI thread via compute().
Map<String, dynamic>? parseNimResponse(String body) {
  Map<String, dynamic>? data;
  try {
    data = jsonDecode(body) as Map<String, dynamic>?;
  } catch (_) {
    return null;
  }
  if (data == null) return null;
  final choices = data['choices'] as List<dynamic>?;
  if (choices == null || choices.isEmpty) return null;
  final message = choices.first['message'] as Map<String, dynamic>?;
  if (message == null) return null;

  final content = message['content'] as String?;
  final rawCalls = message['tool_calls'] as List<dynamic>? ?? const [];
  final calls = <Map<String, dynamic>>[];
  for (final raw in rawCalls) {
    if (raw is! Map<String, dynamic>) continue;
    final function = raw['function'] as Map<String, dynamic>?;
    if (function == null) continue;
    final name = function['name'] as String? ?? '';
    if (name.isEmpty) continue;
    final rawArgs = function['arguments'];
    Map<String, dynamic> args;
    if (rawArgs is String) {
      try {
        args = jsonDecode(rawArgs) as Map<String, dynamic>? ?? {};
      } catch (_) {
        args = {};
      }
    } else if (rawArgs is Map<String, dynamic>) {
      args = rawArgs;
    } else {
      args = {};
    }
    calls.add({
      'id': raw['id'] as String? ?? 'tool_${calls.length}',
      'name': name,
      'arguments': args,
    });
  }

  return {
    'content': content,
    'tool_calls': calls,
    'usage': data['usage'],
  };
}
