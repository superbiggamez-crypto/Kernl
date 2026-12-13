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
    expect(parser.parse('more like this').intent,
        OfflineDjIntent.moreLikeThis);
  });
}
