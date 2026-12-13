import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _source(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  test('bottom bar uses solid surface instead of a translucent gradient', () {
    final main = _source('lib/main.dart');
    final bottom = main.substring(main.indexOf('Widget _bottomBar()'));
    expect(bottom, contains('color: AppColors.background'));
    expect(bottom, contains('top: BorderSide(color: AppColors.divider'));
    expect(bottom, isNot(contains('gradient: LinearGradient')));
  });

  test('text fields and chips inherit the dark theme', () {
    final theme = _source('lib/ui/app_theme.dart');
    expect(theme, contains('inputDecorationTheme: InputDecorationTheme'));
    expect(theme, contains('chipTheme: ChipThemeData'));
    expect(theme, contains('backgroundColor: AppColors.highlight'));
  });

  test('player surfaces do not show brand-identity pills', () {
    final panel = _source('lib/ui/widgets/dj_panel.dart');
    final mini = _source('lib/ui/widgets/mini_player.dart');
    final player = _source('lib/ui/player_screen.dart');
    final combined = '$panel\n$mini\n$player';
    expect(combined, isNot(contains('· Kernl DJ')));
    expect(combined, isNot(contains('Kernl DJ online')));
  });

  test('DJ panel still lifts the whole sheet for the keyboard', () {
    final panel = _source('lib/ui/widgets/dj_panel.dart');
    expect(panel, contains('MediaQuery.of(sheetContext).viewInsets.bottom'));
    expect(panel, contains('FocusScope.of(context).unfocus()'));
  });
}
