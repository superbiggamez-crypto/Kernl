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
    if (!await dir.exists()) return const <File>[];
    const extensions = {'.m4a', '.opus', '.mp4', '.mp3', '.webm'};
    final files = <File>[];
    await for (final entity in dir.list(recursive: false)) {
      if (entity is! File) continue;
      final name = path.basename(entity.path);
      if (name.startsWith('kernl_') && extensions.any(name.endsWith)) {
        files.add(entity);
      }
    }
    return files;
  }

  Future<void> cleanup() async {
    try {
      final files = await _kernlFiles();
      final stats = <_TempFileStat>[];
      var total = 0;
      for (final file in files) {
        try {
          final stat = await file.stat();
          if (stat.type != FileSystemEntityType.file) continue;
          stats.add(_TempFileStat(file, stat.size, stat.modified));
          total += stat.size;
        } catch (_) {
          // A file can disappear between listing and stat.
        }
      }

      // Oldest first until the directory is back under the cap. All file work
      // is async so a large legacy cache cannot hitch the UI isolate.
      stats.sort((a, b) => a.modified.compareTo(b.modified));
      for (final item in stats) {
        if (total <= _maxBytes) break;
        try {
          await item.file.delete();
          total -= item.size;
        } catch (_) {
          // A file can disappear between stat and deletion.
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

  /// Delete the most recently created temp file (the current playback file).
  Future<void> deleteCurrentTempFile() async {
    try {
      final files = await _kernlFiles();
      if (files.isEmpty) return;
      // Sort by modified time, newest first
      files.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
      if (files.isNotEmpty) {
        await files.first.delete();
      }
    } catch (_) {
      // Best effort cleanup
    }
  }
}

class _TempFileStat {
  final File file;
  final int size;
  final DateTime modified;

  const _TempFileStat(this.file, this.size, this.modified);
}
