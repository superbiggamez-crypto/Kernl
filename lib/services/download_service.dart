import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../models/track.dart';

/// Background download service for offline audio files.
///
/// Uses HTTP downloads and stores files in the app's documents directory
/// under a "Downloads" subfolder. Downloads are keyed by track, not by the
/// signed CDN URL, so the same song is reused after its URL expires.
class DownloadService {
  DownloadService._();
  static final DownloadService instance = DownloadService._();

  final _downloads = <String, Future<void>>{};
  final _progress = <String, double>{};

  final StreamController<double> _progressController =
      StreamController<double>.broadcast();
  Stream<double> get progressStream => _progressController.stream;

  static String trackKey(Track track) => '${track.source}|${track.id}';

  /// Download a file from [url] and save it to the downloads directory.
  /// Returns the local file path.
  Future<String> download(String url, String fileName,
      {void Function(double progress)? onProgress}) async {
    final key = fileName;
    final existing = _downloads[key];
    if (existing != null) {
      await existing;
      return getFilePath(fileName);
    }
    final download = _downloadFile(url, fileName, key, onProgress: onProgress);
    _downloads[key] = download;
    try {
      await download;
    } finally {
      _downloads.remove(key);
    }
    return getFilePath(fileName);
  }

  /// Downloads the stream currently used by [track] in the background.
  /// Returns the local path, or null when the download cannot be completed.
  Future<String?> downloadTrack(
    Track track,
    String url, {
    void Function(double progress)? onProgress,
  }) async {
    final key = trackKey(track);
    if (track.localPath != null && File(track.localPath!).existsSync()) {
      return track.localPath;
    }
    final fileName = _fileNameFor(track);
    try {
      if (await isDownloaded(fileName)) return await getFilePath(fileName);
      if (url.startsWith('file:') || url.isEmpty) return null;
      return await download(url, fileName, onProgress: onProgress);
    } catch (e, st) {
      debugPrint('KERNL download failed for $key: $e\n$st');
      return null;
    }
  }

  Future<String?> localPathFor(Track track) async {
    if (track.localPath != null && File(track.localPath!).existsSync()) {
      return track.localPath;
    }
    try {
      final fileName = _fileNameFor(track);
      if (!await isDownloaded(fileName)) return null;
      return await getFilePath(fileName);
    } catch (_) {
      // path_provider is unavailable in unit tests and on unsupported hosts.
      return null;
    }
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
    final response = await request.send();
    if (response.statusCode != 200) {
      if (await file.exists()) await file.delete();
      throw HttpException(
        'Download failed with status ${response.statusCode}',
        uri: Uri.parse(url),
      );
    }

    final totalLength = int.tryParse(
      response.headers['content-length'] ?? '0',
    ) ?? 0;
    var downloaded = 0;
    var firstChunk = true;
    await for (final chunk in response.stream) {
      await file.writeAsBytes(
        chunk,
        mode: firstChunk ? FileMode.write : FileMode.append,
      );
      firstChunk = false;
      downloaded += chunk.length;
      final progress = totalLength > 0 ? downloaded / totalLength : 0.0;
      _progress[key] = progress;
      _progressController.add(progress);
      onProgress?.call(progress);
    }
    if (downloaded == 0) {
      if (await file.exists()) await file.delete();
      throw const HttpException('Download produced no data');
    }
    _progress[key] = 1.0;
    _progressController.add(1.0);
    return filePath;
  }

  String _fileNameFor(Track track) {
    final safeId = track.id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final safeSource = track.source.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return '${safeSource}_$safeId.m4a';
  }

  /// Get the local file path for a downloaded file.
  Future<String> getFilePath(String fileName) async {
    final dir = await getApplicationDocumentsDirectory();
    return '${dir.path}/Downloads/$fileName';
  }

  /// Check if a file has been downloaded and is non-empty.
  Future<bool> isDownloaded(String fileName) async {
    final file = File(await getFilePath(fileName));
    return file.existsSync() && file.lengthSync() > 0;
  }

  /// Get the download progress for a file (0.0 to 1.0).
  double getProgress(String key) => _progress[key] ?? 0.0;

  /// Cancel all downloads.
  Future<void> cancelAll() async {
    _downloads.clear();
    _progress.clear();
    await _progressController.close();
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
