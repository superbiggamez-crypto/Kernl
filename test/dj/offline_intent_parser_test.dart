import 'package:flutter_test/flutter_test.dart';

import 'package:kernl/services/dj/offline_intent_parser.dart';

void main() {
  const parser = OfflineIntentParser();

  test('parses explicit play request', () {
    final result = parser.parse('play Fallin Apart by Karan Aujla');
    expect(result.intent, OfflineDjIntent.play);
    expect(result.query, 'fallin apart karan aujla');
  });

  test('parses vibe and block intents', () {
    expect(parser.parse('something chill for studying').intent,
        OfflineDjIntent.chill);
    expect(parser.parse('no more Drake tonight').query, 'drake');
    expect(parser.parse('no more Drake tonight').intent,
        OfflineDjIntent.blockArtist);
  });

  test('parses skip and more-like-this', () {
    expect(parser.parse('skip').intent, OfflineDjIntent.skip);
    expect(parser.parse('skip this song').intent, OfflineDjIntent.skip);
    expect(parser.parse('more like this').intent, OfflineDjIntent.moreLikeThis);
  });

  test('skip this artist blocks the artist instead of skipping the track', () {
    final result = parser.parse('skip this artist');
    expect(result.intent, OfflineDjIntent.blockArtist);
    expect(result.query, isEmpty);
    expect(parser.parse('skip artist Drake').query, 'drake');
  });

  test('recognizes polite track-skip phrasing without matching artist skips',
      () {
    expect(parser.parse('skip this song please').intent, OfflineDjIntent.skip);
    expect(parser.parse('next song please').intent, OfflineDjIntent.skip);
    expect(parser.parse('skip this artist please').intent,
        OfflineDjIntent.blockArtist);
  });
}
