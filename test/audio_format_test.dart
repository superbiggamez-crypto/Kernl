import 'package:flutter_test/flutter_test.dart';
import 'package:kernl/services/extractor_service.dart';

void main() {
  group('iOS-safe stream selection', () {
    test('rejects WebM/Opus and prefers AAC itag 140', () {
      final url = pickIosAudioUrl(<Map<String, dynamic>>[
        <String, dynamic>{
          'url': 'https://cdn.example/opus',
          'mime': 'audio/webm; codecs=opus',
          'bitrate': 160,
          'itag': 251,
        },
        <String, dynamic>{
          'url': 'https://cdn.example/aac',
          'mime': 'audio/mp4; codecs=mp4a.40.2',
          'bitrate': 128,
          'itag': 140,
        },
        <String, dynamic>{
          'url': 'https://cdn.example/other-aac',
          'mime': 'audio/mp4; codecs=mp4a.40.5',
          'bitrate': 192,
          'itag': 141,
        },
      ]);

      expect(url, 'https://cdn.example/aac');
    });

    test('throws instead of falling back to an unsupported codec', () {
      expect(
        () => pickIosAudioUrl(<Map<String, dynamic>>[
          <String, dynamic>{
            'url': 'https://cdn.example/opus',
            'mime': 'audio/webm; codecs=opus',
            'bitrate': 160,
            'itag': 251,
          },
        ]),
        throwsA(isA<ExtractionException>()),
      );
    });

    test('SoundCloud keeps MP3/HLS and drops Opus', () {
      final chosen = pickSoundCloudUrl(<Map<String, dynamic>>[
        <String, dynamic>{
          'protocol': 'progressive',
          'mime': 'audio/ogg; codecs=opus',
          'url': 'https://cdn.example/opus',
        },
        <String, dynamic>{
          'protocol': 'progressive',
          'mime': 'audio/mpeg',
          'url': 'https://cdn.example/mp3',
        },
      ]);

      expect(chosen['url'], 'https://cdn.example/mp3');
    });

    test('relative Invidious URLs are upgraded to HTTPS', () {
      final extractor = ExtractorService();
      addTearDown(extractor.dispose);

      expect(
        extractor.absoluteStreamUrl(
          'https://inv.example',
          '/latest_version?id=abc&itag=140&local=true',
        ),
        'https://inv.example/latest_version?id=abc&itag=140&local=true',
      );
      expect(
        extractor.absoluteStreamUrl(
          'https://inv.example',
          'http://cdn.example/audio.mp4',
        ),
        'https://cdn.example/audio.mp4',
      );
    });
  });
}
