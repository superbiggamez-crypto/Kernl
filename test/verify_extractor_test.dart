// ignore_for_file: avoid_print

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kernl/models/track.dart';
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
    final ytUrl = candidates.first.url;
    print('YT_URL_HOST=${Uri.parse(ytUrl).host}');
    expect(
      await _rangeProbe(ytUrl, extractor.streamHeaders('youtube')),
      isTrue,
      reason: 'YouTube audio URL must serve bytes',
    );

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

    final sc = await extractor
        .search(
          'never gonna give you up',
          source: 'soundcloud',
        )
        .timeout(const Duration(seconds: 25));
    print('SC_RESULTS=${sc.length}');
    expect(sc.isNotEmpty, isTrue);

    Track? playable;
    for (final track in sc.take(3)) {
      try {
        final url = await extractor
            .getStreamUrl(track)
            .timeout(const Duration(seconds: 20));
        if (await _rangeProbe(url, extractor.streamHeaders('soundcloud'))) {
          print('SC_PLAYABLE=${track.id}');
          playable = track;
          break;
        }
      } catch (e) {
        print('SC_SKIP=${track.id}: $e');
      }
    }
    expect(playable, isNotNull);

    final mixed = await extractor
        .search(
          'never gonna give you up',
          source: 'all',
        )
        .timeout(const Duration(seconds: 25));
    print('MIXED_RESULTS=${mixed.length}');
    expect(mixed.isNotEmpty, isTrue);
  },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: runLive ? false : 'set KERNL_LIVE_TESTS=1 to run network tests');
}
