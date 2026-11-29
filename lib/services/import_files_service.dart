import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Import local audio files from the Files app, iCloud Drive, etc.
/// Uses UIDocumentPickerViewController on iOS.
class ImportFilesService {
  ImportFilesService._();
  static final ImportFilesService instance = ImportFilesService._();

  /// Pick one or more audio files from the file picker.
  /// Returns the list of local file paths that were copied to the app's
  /// downloads directory.
  Future<List<String>> importAudioFiles() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.audio,
        allowMultiple: true,
      );

      if (result == null || result.files.isEmpty) {
        return <String>[];
      }

      final importedPaths = <String>[];
      final dir = await getApplicationDocumentsDirectory();
      final downloadDir = Directory('${dir.path}/Downloads');
      if (!await downloadDir.exists()) {
        await downloadDir.create(recursive: true);
      }

      for (final file in result.files) {
        final filePath = file.path;
        if (filePath == null) continue;
        final source = File(filePath);
        final fileName = source.path.split('/').last;
        final destination = File('${downloadDir.path}/$fileName');

        // Copy the file to the downloads directory
        await source.copy(destination.path);
        importedPaths.add(destination.path);
      }

      return importedPaths;
    } catch (e) {
      return <String>[];
    }
  }

  /// Pick a single audio file from the file picker.
  Future<String?> importSingleAudioFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.audio,
        allowMultiple: false,
      );

      if (result == null || result.files.isEmpty) return null;
      final file = result.files.first;
      if (file.path == null) return null;

      final filePath = file.path!;
      final source = File(filePath);
      final fileName = source.path.split('/').last;

      final dir = await getApplicationDocumentsDirectory();
      final downloadDir = Directory('${dir.path}/Downloads');
      if (!await downloadDir.exists()) {
        await downloadDir.create(recursive: true);
      }

      final destination = File('${downloadDir.path}/$fileName');
      await source.copy(destination.path);
      return destination.path;
    } catch (e) {
      return null;
    }
  }
}

/// Legacy getter for compatibility.
Future<List<String>> importAudioFiles() async {
  return ImportFilesService.instance.importAudioFiles();
}

/// Legacy getter for compatibility.
Future<String?> importSingleAudioFile() async {
  return ImportFilesService.instance.importSingleAudioFile();
}
