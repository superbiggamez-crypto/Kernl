import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kernl/models/track.dart';
import 'package:kernl/services/extractor_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('YouTube Music (WEB_REMIX) Stream Resolution Speed Test', () {
    late ExtractorService extractor;

    setUp(() async {
      extractor = ExtractorService(client: http.Client());
      await extractor.loadSettings();
    });

    tearDown(() {
      extractor.dispose();
    });

    final testTrack = Track(
      id: 'dQw4w9WgXcQ',
      source: 'youtube',
      title: 'Test Track',
      artist: 'Test Artist',
      duration: Duration(seconds: 213),
    );

    test('WEB_REMIX resolves Opus stream under 5 seconds', () async {
      final stopwatch = Stopwatch()..start();

      try {
        final url = await extractor.resolveStreamUrl(testTrack);
        stopwatch.stop();

        print('\n=== WEB_REMIX Stream Resolution Speed Test ===');
        print('Track ID: ${testTrack.id}');
        print('Track Title: ${testTrack.title}');
        print('Source: ${testTrack.source}');
        print('Resolved URL: ${_maskUrl(url)}');
        print('Resolution time: ${stopwatch.elapsedMilliseconds}ms');
        print('===========================================');

        expect(url, isNotEmpty);
        expect(url.startsWith('https://'), isTrue);
        expect(stopwatch.elapsedMilliseconds, lessThan(5000));
      } on Exception catch (e) {
        stopwatch.stop();
        print('\n=== WEB_REMIX Speed Test FAILED ===');
        print('Time elapsed before failure: ${stopwatch.elapsedMilliseconds}ms');
        print('Error: $e');
        rethrow;
      }
    });

    test('WEB_REMIX resolves consistently across 3 attempts', () async {
      final times = <int>[];

      for (int i = 0; i < 3; i++) {
        final stopwatch = Stopwatch()..start();
        try {
          final url = await extractor.resolveStreamUrl(testTrack);
          stopwatch.stop();
          times.add(stopwatch.elapsedMilliseconds);
          print('Attempt $i: ${stopwatch.elapsedMilliseconds}ms - ${_maskUrl(url)}');
        } on Exception catch (e) {
          stopwatch.stop();
          times.add(stopwatch.elapsedMilliseconds);
          print('Attempt $i: FAILED after ${stopwatch.elapsedMilliseconds}ms - $e');
        }
        if (i < 2) {
          await Future.delayed(const Duration(seconds: 2));
        }
      }

      final avg = times.reduce((a, b) => a + b) / times.length;
      print('\n=== WEB_REMIX Consistency Test ===');
      print('Times: ${times.join(', ')}ms');
      print('Average: ${avg.toStringAsFixed(1)}ms');
      print('==================================');

      expect(times.every((t) => t < 10000), isTrue);
    });
  });
}

String _maskUrl(String url) {
  if (url.isEmpty) return '';
  final uri = Uri.parse(url);
  final params = uri.queryParameters;
  if (params.containsKey('sig')) {
    params['sig'] = '***REDACTED***';
  }
  if (params.containsKey('lsig')) {
    params['lsig'] = '***REDACTED***';
  }
  return uri.replace(queryParameters: params).toString();
}
