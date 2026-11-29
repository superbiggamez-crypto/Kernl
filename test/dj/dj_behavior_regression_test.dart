import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kernl/services/dj/dj_config.dart';

String _source(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('DJ voice defaults are quiet and natural', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final config = DjConfig();
    await config.load();

    expect(config.speechRate, DjConfig.defaultSpeechRate);
    expect(config.speechRate, lessThanOrEqualTo(0.6));
    expect(config.talkFrequency, DjTalkFrequency.onlyWhenChatting);
    expect(config.talkEveryNSongs, 0);
  });

  test('DJ scripts and prompts no longer advertise slogans or brand IDs',
      () async {
    final scripts = _source('lib/services/dj/dj_scripts.dart');
    final prompts = _source('lib/services/dj/dj_prompts.dart');
    final lowerScripts = scripts.toLowerCase();

    expect(lowerScripts, isNot(contains('no ads')));
    expect(lowerScripts, isNot(contains('your way')));
    expect(scripts, isNot(contains('Kernl DJ online')));
    expect(scripts, isNot(contains('Kernl DJ here')));
    // The prompt must explicitly forbid those phrases, not contain them as
    // spoken examples.
    expect(prompts.toLowerCase(), contains('no station ids'));
    expect(prompts.toLowerCase(), contains('brand names'));
  });

  test('DJ speaks at most a short sentence and never over a song by default',
      () {
    final controller = _source('lib/services/dj/dj_controller.dart');
    expect(controller, contains('maxWords: 14'));
    expect(controller, contains('allowOverMusic'));
    expect(controller, contains('player.isPlaying'));
    expect(controller, contains('_pendingSpeech'));
  });

  test('starting the DJ always curates immediately', () {
    final controller = _source('lib/services/dj/dj_controller.dart');
    final start = controller.substring(
      controller.indexOf('Future<void> start()'),
      controller.indexOf('Future<void> stop()'),
    );
    expect(start, contains('_refillAutomatic(force: true)'));
    expect(start, isNot(contains('if (player.currentTrack == null)')));
  });

  test('AI DJ searches only songs and keeps tracks on a later loop failure',
      () {
    final extractor = _source('lib/services/extractor_service.dart');
    final curator = _source('lib/services/dj/ai_dj_curator.dart');

    expect(extractor, contains('bool songsOnly = false'));
    expect(extractor, contains('results.where(isSongTrack)'));
    expect(curator, contains('extractor.search(query, songsOnly: true)'));
    expect(curator, contains('if (selected.isEmpty)'));
    expect(curator, isNot(contains('if (loop.fellBack || selected.isEmpty)')));
  });

  test('search_catalog queues its findings instead of only describing them', () {
    final curator = _source('lib/services/dj/ai_dj_curator.dart');
    final block = curator.substring(
      curator.indexOf("case 'search_catalog':"),
      curator.indexOf("case 'say':"),
    );
    expect(block, contains('selected.add(track)'));
    expect(block, contains("effects['found'] = added"));
  });
}
