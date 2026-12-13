import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('DJ panel lifts the whole sheet when the keyboard opens', () {
    final source = File('lib/ui/widgets/dj_panel.dart').readAsStringSync();

    expect(
        source.contains('builder: (sheetContext) => AnimatedPadding('), isTrue);
    expect(
      source.contains('MediaQuery.of(sheetContext).viewInsets.bottom'),
      isTrue,
    );
    // The old layout padded only the input row and left the field covered.
    expect(
      source.contains('bottom: MediaQuery.of(context).viewInsets.bottom'),
      isFalse,
    );
  });

  test('DJ chat closes the keyboard after sending', () {
    final source = File('lib/ui/widgets/dj_panel.dart').readAsStringSync();

    expect(source.contains('FocusScope.of(context).unfocus()'), isTrue);
  });
}
