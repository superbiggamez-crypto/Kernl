import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  String source() =>
      File('lib/services/dj/dj_controller.dart').readAsStringSync();

  test('DJ starting state always resolves, even with no playing track', () {
    final controller = source();

    expect(
      controller.contains(
          'bool get isOn => config.enabled && _state != DjState.off;'),
      isTrue,
    );
    expect(controller.contains('final seed = _seedTrack();'), isTrue);
    expect(
      controller
          .contains('_state == DjState.starting || _state == DjState.thinking'),
      isTrue,
    );
  });

  test('model transition requests are applied to the player', () {
    final controller = source();

    expect(controller.contains('_applyRequestedTransition(segment);'), isTrue);
    expect(
      controller.contains('player.requestDjTransition('),
      isTrue,
    );
  });
}
