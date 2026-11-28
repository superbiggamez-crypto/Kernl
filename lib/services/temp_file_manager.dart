import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

/// Manages temporary playback files — real filesystem operations only.
///
/// RULES (enforced here):
/// - Save incoming audio to the app's temporary cache directory ONLY.
/// - Filename: [trackId].[extension] (e.g., dQw4w9WgXcQ.m4a)
/// - Only ONE temp file exists at a time.
/// - DELETE: new song starts, user skips, song finishes, app closes.
class TempFileManager {
  TempFileManager._();
  static final TempFileManager instance = TempFileManager._();

  Directory? _tempDir;

  Future<Directory> get _dir async {
    _tempDir ??= await getTemporaryDirectory();
    return _tempDir!;
  }

  /// Path for a given track's temp file.
  File _fileFor(String trackId, String extension) {
    final dir = _tempDir;
    final folder = dir?.path ?? '';
    return File(path.join(folder, 'kernl_$trackId.$extension'));
  }

  /// Resolve the extension of an existing temp file for [trackId], if any.
  Future<String?> _existingExtension(String trackId) async {
    await _dir; // ensure temp dir is initialized
    const candidates = ['m4a', 'opus', 'mp4', 'mp3', 'webm'];
    for (final ext in candidates) {
      final file = _fileFor(trackId, ext);
      if (await file.exists()) return ext;
    }
    return null;
  }

  /// Returns the currently cached temp file, if any.
  Future<File?> currentTempFile() async {
    final trackId = _currentTrackId;
    if (trackId == null) return null;
    final ext = await _existingExtension(trackId);
    if (ext == null) return null;
    return _fileFor(trackId, ext);
  }

  String? _currentTrackId;

  /// Save audio bytes to a temp file named [trackId].[extension].
  /// Deletes any previously existing temp file first (only ONE at a time).
  Future<File> saveAudio(
      {required Uint8List data, required String trackId, required String extension}) async {
    // Enforce only one temp file at a time: remove previous.
    await deleteCurrentTempFile();

    // Ensure _tempDir is initialized before _fileFor is used.
    await _dir;

    _currentTrackId = trackId;
    final file = _fileFor(trackId, extension);
    await file.writeAsBytes(data, flush: true);
    return file;
  }

  /// Delete the current temp file (if any).
  Future<void> deleteCurrentTempFile() async {
    final trackId = _currentTrackId;
    if (trackId != null) {
      await deleteTempFile(trackId);
    }
    _currentTrackId = null;
  }

  /// Delete a specific track's temp file.
  Future<void> deleteTempFile(String trackId) async {
    final ext = await _existingExtension(trackId);
    if (ext == null) return;
    final file = _fileFor(trackId, ext);
    if (await file.exists()) {
      await file.delete();
    }
    if (_currentTrackId == trackId) _currentTrackId = null;
  }

  /// Clear only Kernl's own cached audio files. Never touch other app files.
  Future<void> clearAllTempFiles() async {
    final dir = await _dir;
    const extensions = ['m4a', 'opus', 'mp4', 'mp3', 'webm'];

    for (final entity in dir.listSync(recursive: false)) {
      if (entity is! File) continue;
      final name = path.basename(entity.path);
      final isKernlAudio = name.startsWith('kernl_') &&
          extensions.any((ext) => name.endsWith('.$ext'));
      if (!isKernlAudio) continue;

      try {
        await entity.delete();
      } catch (_) {}
    }
    _currentTrackId = null;
  }
}
