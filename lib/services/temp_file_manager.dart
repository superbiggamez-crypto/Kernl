import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

/// Cleans up legacy audio files left by older builds.
///
/// Kernl now streams directly from just_audio and never downloads a whole
/// track. This service keeps storage bounded and runs cleanup off the startup
/// path.
class TempFileManager {
  TempFileManager._();
  static final TempFileManager instance = TempFileManager._();

  static const int _maxBytes = 48 * 1024 * 1024;
  static const Duration _cleanupInterval = Duration(hours: 1);

  Future<Directory>? _dirFuture;
  Timer? _cleanupTimer;
  bool _started = false;

  Future<Directory> get _dir => _dirFuture ??= getTemporaryDirectory();

  /// Start scheduled cleanup. Safe to call more than once; never awaited by
  /// the UI startup path.
  void startCleanup() {
    if (_started) return;
    _started = true;
    _cleanupTimer = Timer.periodic(_cleanupInterval, (_) {
      unawaited(cleanup());
    });
    unawaited(cleanup());
  }

  Future<List<File>> _kernlFiles() async {
    final dir = await _dir;
    if (!dir.existsSync()) return const <File>[];
    const extensions = {'.m4a', '.opus', '.mp4', '.mp3', '.webm'};
    return dir
        .listSync(recursive: false)
        .whereType<File>()
        .where((file) {
          final name = path.basename(file.path);
          return name.startsWith('kernl_') &&
              extensions.any(name.endsWith);
        })
        .toList();
  }

  Future<void> cleanup() async {
    try {
      final files = await _kernlFiles();
      var total = files.fold<int>(0, (sum, file) {
        return sum + (file.existsSync() ? file.lengthSync() : 0);
      });

      // Oldest first until the directory is back under the cap.
      files.sort((a, b) {
        final aTime = a.existsSync() ? a.lastModifiedSync() : DateTime.fromMillisecondsSinceEpoch(0);
        final bTime = b.existsSync() ? b.lastModifiedSync() : DateTime.fromMillisecondsSinceEpoch(0);
        return aTime.compareTo(bTime);
      });

      for (final file in files) {
        if (total <= _maxBytes) break;
        try {
          final size = file.existsSync() ? file.lengthSync() : 0;
          file.deleteSync();
          total -= size;
        } catch (_) {
          // A file can disappear between listing and deletion.
        }
      }
    } catch (_) {
      // Cleanup is best-effort and must never break playback.
    }
  }

  Future<void> clearAllTempFiles() async {
    for (final file in await _kernlFiles()) {
      try {
        await file.delete();
      } catch (_) {}
    }
  }

  void dispose() {
    _cleanupTimer?.cancel();
    _cleanupTimer = null;
    _started = false;
  }
}
