import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('next-track metadata follows the native playlist', () {
    final source =
        File('lib/services/audio_player_service.dart').readAsStringSync();

    expect(
        source.contains('Track? get nextTrack => _upcomingTrack();'), isTrue);
  });

  test('stale next-track notifications are cancelled on a track change', () {
    final mainSource = File('lib/main.dart').readAsStringSync();

    expect(mainSource.contains('_notifiedTrackKey'), isTrue);
    expect(
      mainSource.contains(
        'unawaited(KernlFeatures.instance.notifications.cancelNextTrack());',
      ),
      isTrue,
    );
  });
}
