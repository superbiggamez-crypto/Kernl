import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Background download service for offline audio files.
///
/// Uses HTTP downloads and stores files in the app's documents directory
/// under a "Downloads" subfolder.
class DownloadService {
  DownloadService._();
  static final DownloadService instance = DownloadService._();

  final _downloads = <String, Future<void>>{};
  final _progress = <String, double>{};

  StreamController<double>? _progressController;
  Stream<double> get progressStream =>
      _progressController?.stream ?? const Stream.empty();

  /// Download a file from [url] and save it to the downloads directory.
  /// Returns the local file path.
  Future<String> download(String url, String fileName,
      {void Function(double progress)? onProgress}) async {
    final key = '$url|$fileName';
    if (_downloads.containsKey(key)) {
      return _downloads[key]!.then((_) => getFilePath(fileName));
    }

    final download = _downloadFile(url, fileName, key, onProgress: onProgress);
    _downloads[key] = download;
    return download.then((_) => getFilePath(fileName));
  }

  Future<String> _downloadFile(String url, String fileName, String key,
      {void Function(double progress)? onProgress}) async {
    final dir = await getApplicationDocumentsDirectory();
    final downloadDir = Directory('${dir.path}/Downloads');
    if (!await downloadDir.exists()) {
      await downloadDir.create(recursive: true);
    }

    final filePath = '${downloadDir.path}/$fileName';
    final file = File(filePath);

    final request = http.Request('GET', Uri.parse(url));
    final streamedResponse = await request.send();

    final totalLength = int.tryParse(
      streamedResponse.headers['content-length'] ?? '0',
    ) ?? 0;
    var downloaded = 0;

    await for (final chunk in streamedResponse.stream) {
      await file.writeAsBytes(chunk, mode: FileMode.append);
      downloaded += chunk.length;
      final progress = totalLength > 0 ? downloaded / totalLength : 0.0;
      _progress[key] = progress;
      _progressController?.add(progress);
      onProgress?.call(progress);
    }

    return filePath;
  }

  /// Get the local file path for a downloaded file.
  Future<String> getFilePath(String fileName) async {
    final dir = await getApplicationDocumentsDirectory();
    return '${dir.path}/Downloads/$fileName';
  }

  /// Check if a file has been downloaded.
  Future<bool> isDownloaded(String fileName) async {
    return File(await getFilePath(fileName)).existsSync();
  }

  /// Get the download progress for a file (0.0 to 1.0).
  double getProgress(String key) {
    return _progress[key] ?? 0.0;
  }

  /// Cancel all downloads.
  Future<void> cancelAll() async {
    _downloads.clear();
    _progress.clear();
    await _progressController?.close();
    _progressController = null;
  }
}

/// Legacy getter for compatibility.
Future<String> getFilePath(String fileName) async {
  return DownloadService.instance.getFilePath(fileName);
}

/// Check if a file has been downloaded.
Future<bool> isDownloaded(String fileName) async {
  return DownloadService.instance.isDownloaded(fileName);
}

/// Get the download progress for a file (0.0 to 1.0).
double getDownloadProgress(String key) {
  return DownloadService.instance.getProgress(key);
}
