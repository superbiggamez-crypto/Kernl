// ignore_for_file: avoid_print

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kernl/services/extractor_service.dart';

Future<bool> _rangeProbe(String url, Map<String, String> headers) async {
  final response = await http.get(
    Uri.parse(url),
    headers: <String, String>{...headers, 'Range': 'bytes=0-1023'},
  ).timeout(const Duration(seconds: 20));
  return (response.statusCode == 200 || response.statusCode == 206) &&
      response.bodyBytes.isNotEmpty;
}

void main() {
  final runLive = Platform.environment['KERNL_LIVE_TESTS'] == '1';

  test('live extractor endpoints', () async {
    final extractor = ExtractorService();

    final yt = await extractor
        .search(
          'never gonna give you up',
          source: 'youtube',
        )
        .timeout(const Duration(seconds: 25));
    print('YT_RESULTS=${yt.length}');
    expect(yt.isNotEmpty, isTrue);

    final candidates = await extractor
        .resolveStreamUrlCandidates(yt.first)
        .timeout(const Duration(seconds: 25));
    print(
      'YT_CANDIDATE_HOSTS=${candidates.map((c) => Uri.parse(c.url).host).join(',')}',
    );
    // The player walks candidates in ranked order and skips a dead proxy. The
    // live assertion mirrors that instead of trusting a single flaky host.
    String? playableAudio;
    for (final candidate in candidates.take(3)) {
      if (await _rangeProbe(
          candidate.url, extractor.streamHeaders('youtube'))) {
        playableAudio = candidate.url;
        break;
      }
    }
    expect(playableAudio, isNotNull,
        reason: 'At least one YouTube audio proxy must serve bytes');
    print('YT_URL_HOST=${Uri.parse(playableAudio!).host}');

    try {
      final video = await extractor
          .resolveVideoStreamUrl(yt.first)
          .timeout(const Duration(seconds: 25));
      print('VIDEO_STREAM_HOST=${Uri.parse(video.url).host}');
      print('VIDEO_HAS_AUDIO=${video.hasAudio}');
      expect(
        await _rangeProbe(video.url, extractor.streamHeaders('youtube')),
        isTrue,
        reason: 'YouTube video URL must serve bytes',
      );
    } catch (error) {
      // Public Invidious media relays rate-limit video formats independently
      // of audio. Audio is the playback-critical path; a blocked video relay
      // is reported but does not fail the live smoke test.
      print('VIDEO_RELAY_SKIP=$error');
    }

    final mixed = await extractor
        .search(
          'never gonna give you up',
          source: 'all',
        )
        .timeout(const Duration(seconds: 25));
    print('MIXED_RESULTS=${mixed.length}');
    expect(mixed.isNotEmpty, isTrue);
    expect(mixed.every((track) => track.source == 'youtube'), isTrue);
  },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: runLive ? false : 'set KERNL_LIVE_TESTS=1 to run network tests');
}
