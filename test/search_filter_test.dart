import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kernl/models/track.dart';
import 'package:kernl/services/extractor_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

Track _track(String title, Duration duration) => Track(
      id: title,
      source: 'youtube',
      title: title,
      artist: 'Artist',
      duration: duration,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('Songs filter rejects videos, shorts and spoken uploads', () {
    final extractor = ExtractorService();
    addTearDown(extractor.dispose);

    expect(
      extractor.isSongTrack(
          _track('Song (Official Audio)', const Duration(minutes: 3))),
      isTrue,
    );
    expect(
      extractor.isSongTrack(_track('Song', const Duration(minutes: 2))),
      isTrue,
    );
    for (final title in <String>[
      'Song (Official Video)',
      'Song (Official Music Video)',
      'Song | VEVO',
      'Song (Live at Wembley)',
      'Song (Live Session)',
      'Song (Karaoke)',
      'Song (Trailer)',
      'Song (Shorts)',
      'Song (Reaction)',
    ]) {
      expect(
        extractor.isSongTrack(_track(title, const Duration(minutes: 3))),
        isFalse,
        reason: title,
      );
    }
    expect(
      extractor.isSongTrack(_track('Song', const Duration(seconds: 20))),
      isFalse,
    );
  });

  test('artist uploads keep songs and attach the channel ID', () async {
    final client = MockClient((request) async {
      final url = request.url.toString();
      if (url.contains('api.invidious.io/instances.json')) {
        return http.Response(
          jsonEncode(<dynamic>[
            <dynamic>[
              'https://inv.test',
              <String, dynamic>{
                'uri': 'https://inv.test',
                'api': true,
                'type': 'https',
              },
            ],
          ]),
          200,
        );
      }
      if (url.contains('/api/v1/channels/UC123/videos')) {
        return http.Response(
          jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{
              'videoId': 'song1',
              'title': 'Track One (Official Audio)',
              'author': 'Artist',
              'lengthSeconds': 200,
            },
            <String, dynamic>{
              'videoId': 'video1',
              'title': 'Track One (Official Video)',
              'author': 'Artist',
              'lengthSeconds': 200,
            },
          ]),
          200,
        );
      }
      return http.Response('unexpected $url', 404);
    });
    final extractor = ExtractorService(client: client);
    addTearDown(() {
      extractor.dispose();
      client.close();
    });

    final tracks = await extractor.fetchArtistTracks('UC123');

    expect(tracks, hasLength(1));
    expect(tracks.first.id, 'song1');
    expect(tracks.first.artistId, 'UC123');
  });
}
