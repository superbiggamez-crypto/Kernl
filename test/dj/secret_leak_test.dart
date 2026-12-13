import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  // Built from code points so the test itself never contains the needle.
  final needle = String.fromCharCodes([110, 118, 97, 112, 105, 45]);
  final roots = ['lib', 'test', 'ios'];

  test('no secret prefix in source trees or git index', () async {
    final offenders = <String>[];

    for (final root in roots) {
      final dir = Directory(root);
      if (!dir.existsSync()) continue;
      for (final entity in dir.listSync(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final path = entity.path.replaceAll('\\', '/');
        if (path.contains('/Generated/')) continue;
        if (_contains(entity, needle)) offenders.add(path);
      }
    }

    final result = await Process.run('git', ['ls-files', '-z']);
    if (result.exitCode == 0) {
      final paths = result.stdout.toString().split('\x00');
      for (final raw in paths) {
        final path = raw.trim().replaceAll('\\', '/');
        if (path.isEmpty || path.contains('/Generated/')) continue;
        if (!roots.any((r) => path == r || path.startsWith('$r/'))) continue;
        final file = File(raw.trim());
        if (file.existsSync() && _contains(file, needle)) {
          offenders.add('git:$path');
        }
      }
    }

    expect(offenders, isEmpty, reason: 'Found secret prefix in $offenders');
  });

  test('iOS generates secrets without the Swift interpreter', () {
    final project =
        File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();
    expect(project.contains('xcrun swift'), isFalse);
    expect(
      project.contains(
        r'/usr/bin/python3 \"$SRCROOT/scripts/generate_secrets.py\"',
      ),
      isTrue,
    );
  });
}

bool _contains(File file, String needle) {
  try {
    final content = utf8.decode(file.readAsBytesSync(), allowMalformed: true);
    return content.contains(needle);
  } catch (_) {
    return false;
  }
}
