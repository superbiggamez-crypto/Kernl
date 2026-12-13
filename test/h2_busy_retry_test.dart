import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kernl/models/track.dart';
import 'package:kernl/services/extractor_service.dart';

Track _track() => Track(
      id: 'abc123',
      source: 'youtube',
      title: 'Song',
      artist: 'Artist',
      duration: const Duration(minutes: 3),
    );

/// All tiers fail except cobalt; [cobaltFailures] POSTs fail before success.
MockClient _clientWithCobaltSuccessAfter(int cobaltFailures) {
  var posts = 0;
  return MockClient((request) async {
    if (request.method == 'POST') {
      posts++;
      if (posts <= cobaltFailures) return http.Response('busy', 503);
      return http.Response(
        jsonEncode(<String, dynamic>{
          'url': 'https://cobaltapi.cjs.nz/audio/abc123.mp3',
        }),
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    }
    // Invidious/Piped tiers and the background stream probe all fail.
    return http.Response('error', 500);
  });
}

void main() {
  test('retry schedule is 5s then 15s by default', () {
    expect(kBusyRetryFirstDelay, const Duration(seconds: 5));
    expect(kBusyRetrySecondDelay, const Duration(seconds: 15));
  });

  test('retryWhenServersBusy emits status and recovers on a later attempt',
      () async {
    // 3 failed seeds on the first attempt, then success on the second.
    final client = _clientWithCobaltSuccessAfter(4);
    final extractor = ExtractorService(
      client: client,
      firstBusyRetryDelay: const Duration(milliseconds: 1),
      secondBusyRetryDelay: const Duration(milliseconds: 2),
      candidateResolveBudget: const Duration(milliseconds: 20),
    );
    addTearDown(() {
      extractor.dispose();
      client.close();
    });

    final statuses = <BusyRetryStatus>[];
    final subscription = extractor.busyRetryStatus.listen(statuses.add);
    addTearDown(subscription.cancel);

    final candidates = await extractor.retryWhenServersBusy(_track());
    // Broadcast delivery is asynchronous; let the final event land.
    await Future<void>.delayed(Duration.zero);

    expect(candidates.single.resolver, contains('cobalt:'));
    expect(
      statuses.map((s) => s.attempt).toList(),
      equals(<int>[0, 1, 2, 2]), // notice, two retries, resolved
    );
    expect(statuses.first.message, 'All servers are busy. Retrying…');
    expect(statuses.first.nextRetryIn, const Duration(milliseconds: 1));
    expect(statuses[1].nextRetryIn, const Duration(milliseconds: 2));
    expect(statuses[2].nextRetryIn, Duration.zero);
    expect(statuses.last.done, isTrue);
    expect(statuses.last.candidates, isNotNull);
    expect(extractor.lastBusyRetryStatus?.done, isTrue);
  });

  test('exhausted retries emit a done status and throw', () async {
    final client = _clientWithCobaltSuccessAfter(10);
    final extractor = ExtractorService(
      client: client,
      firstBusyRetryDelay: const Duration(milliseconds: 1),
      secondBusyRetryDelay: const Duration(milliseconds: 2),
      candidateResolveBudget: const Duration(milliseconds: 20),
    );
    addTearDown(() {
      extractor.dispose();
      client.close();
    });

    final statuses = <BusyRetryStatus>[];
    extractor.busyRetryStatus.listen(statuses.add);

    await expectLater(
      extractor.retryWhenServersBusy(_track()),
      throwsA(isA<BusyServersException>()),
    );
    await Future<void>.delayed(Duration.zero);
    expect(statuses.length, 4); // notice + two retries + exhausted
    expect(statuses.last.done, isTrue);
    expect(statuses.last.message, contains('busy'));
  });

  test('resolveStreamUrlCandidates fails fast and retries in the background',
      () async {
    // First pass finds every server busy; the background retry succeeds.
    final client = _clientWithCobaltSuccessAfter(3);
    final extractor = ExtractorService(
      client: client,
      firstBusyRetryDelay: const Duration(milliseconds: 100),
      secondBusyRetryDelay: const Duration(milliseconds: 120),
      candidateResolveBudget: const Duration(milliseconds: 20),
    );
    addTearDown(() {
      extractor.dispose();
      client.close();
    });

    final statuses = <BusyRetryStatus>[];
    extractor.busyRetryStatus.listen(statuses.add);

    final stopwatch = Stopwatch()..start();
    await expectLater(
      extractor.resolveStreamUrlCandidates(_track()),
      throwsA(isA<BusyServersException>()),
    );
    stopwatch.stop();
    await Future<void>.delayed(Duration.zero); // broadcast delivery
    expect(stopwatch.elapsedMilliseconds, lessThan(100));
    expect(statuses.first.attempt, 0);
    expect(statuses.first.message, 'All servers are busy. Retrying…');

    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(statuses.last.done, isTrue);
    expect(statuses.last.candidates, isNotNull);
  });
}
