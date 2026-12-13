import 'package:flutter_test/flutter_test.dart';
import 'package:kernl/services/features/clipboard_pattern_service.dart';

void main() {
  final service = ClipboardPatternService();

  group('ClipboardPatternService URLs', () {
    test('recognises Spotify links', () {
      final match = service.detect(
        'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc',
      );
      expect(match.kind, KernlClipboardKind.spotifyUrl);
      expect(match.isUrl, isTrue);
      expect(match.source, 'spotify');
      expect(match.canonicalUrl, contains('open.spotify.com'));
    });

    test('recognises Spotify URI scheme', () {
      final match = service.detect('spotify:track:4uLU6hMCjMI75M1A2tKUQC');
      expect(match.kind, KernlClipboardKind.spotifyUrl);
      expect(match.sourceName, 'spotify');
    });

    test('recognises YouTube and youtu.be links', () {
      for (final url in [
        'https://www.youtube.com/playlist?list=PL123',
        'https://music.youtube.com/watch?v=abc&list=PL123',
        'https://youtu.be/abc123',
      ]) {
        expect(service.detect(url).kind, KernlClipboardKind.youtubeUrl,
            reason: url);
      }
    });

    test('recognises SoundCloud and Deezer links', () {
      expect(
        service.detect('https://soundcloud.com/user/track').kind,
        KernlClipboardKind.soundcloudUrl,
      );
      expect(
        service.detect('https://on.soundcloud.com/abc').kind,
        KernlClipboardKind.soundcloudUrl,
      );
      expect(
        service.detect('https://www.deezer.com/playlist/123').kind,
        KernlClipboardKind.deezerUrl,
      );
      expect(
        service.detect('https://deezer.page.link/xyz').kind,
        KernlClipboardKind.deezerUrl,
      );
    });

    test('recognises Kernl deep links and web links', () {
      expect(
        service.detect('kernl://play?id=abc').kind,
        KernlClipboardKind.kernlUrl,
      );
      expect(
        service.detect('https://kernl.app/track/abc').kind,
        KernlClipboardKind.kernlUrl,
      );
    });

    test('unknown URLs do not masquerade as queries', () {
      final match = service.detect('https://example.com/a-b');
      expect(match.kind, KernlClipboardKind.unknown);
      expect(match.isUrl, isFalse);
      expect(match.isQuery, isFalse);
    });
  });

  group('ClipboardPatternService text queries', () {
    test('detects artist en-dash title', () {
      final match = service.detect('Daft Punk – Get Lucky');
      expect(match.kind, KernlClipboardKind.artistTitleQuery);
      expect(match.artist, 'Daft Punk');
      expect(match.title, 'Get Lucky');
      expect(match.query, 'Daft Punk Get Lucky');
    });

    test('detects em dash and spaced hyphen', () {
      final emDash = service.detect('Nirvana — Smells Like Teen Spirit');
      expect(emDash.kind, KernlClipboardKind.artistTitleQuery);
      expect(emDash.title, 'Smells Like Teen Spirit');

      final hyphen = service.detect('  The Beatles  -  Hey Jude  ');
      expect(hyphen.kind, KernlClipboardKind.artistTitleQuery);
      expect(hyphen.artist, 'The Beatles');
      expect(hyphen.title, 'Hey Jude');
    });

    test('empty and unrelated text is unknown', () {
      expect(service.detect(null).kind, KernlClipboardKind.unknown);
      expect(service.detect('   ').kind, KernlClipboardKind.unknown);
      expect(service.detect('just a search term').kind,
          KernlClipboardKind.unknown);
      expect(service.detect('Artist-Title').kind,
          KernlClipboardKind.unknown);
    });

    test('serialises to a stable map', () {
      final json = service.detect('Artist – Title').toJson();
      expect(json['kind'], 'artistTitleQuery');
      expect(json['artist'], 'Artist');
      expect(json['title'], 'Title');
    });
  });
}
