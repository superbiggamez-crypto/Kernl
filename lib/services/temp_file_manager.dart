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
    return File(path.join(folder, '$trackId.$extension'));
  }

  /// Resolve the extension of an existing temp file for [trackId], if any.
  Future<String?> _existingExtension(String trackId) async {
    await _dir; // ensure temp dir is initialized
    final candidates = ['m4a', 'opus', 'mp4', 'mp3'];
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

  /// Clear ALL temp files in the cache directory (e.g., on app close / settings).
  Future<void> clearAllTempFiles() async {
    final dir = await _dir;
    final entities = dir.listSync(recursive: false);
    for (final entity in entities) {
      if (entity is File) {
        try {
          await entity.delete();
        } catch (_) {}
      }
    }
    _currentTrackId = null;
  }
}
