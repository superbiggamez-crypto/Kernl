import 'dart:async';

import 'package:http/http.dart' as http;

import 'import_models.dart';

/// A playlist source fetcher. Each source implements [canHandle] to claim a
/// URL and [fetch] to retrieve the playlist metadata + tracks.
abstract class PlaylistFetcher {
  /// Whether this fetcher can handle [url].
  bool canHandle(Uri url);

  /// Fetches the playlist. Throws [ImportException] on failure.
  Future<ImportedPlaylist> fetch(Uri url);
}

/// Common error for import failures.
class ImportException implements Exception {
  final String message;
  final String? source;
  const ImportException(this.message, {this.source});

  @override
  String toString() => 'ImportException${source != null ? ' [$source]' : ''}: $message';
}

/// Base HTTP helper with timeouts and friendly errors.
abstract class BasePlaylistFetcher implements PlaylistFetcher {
  final http.Client _client;

  BasePlaylistFetcher({http.Client? client}) : _client = client ?? http.Client();

  /// Performs a GET with an 8s timeout. Throws [ImportException] on >= 400.
  Future<http.Response> get({required Uri uri}) async {
    final response = await _client.get(uri).timeout(const Duration(seconds: 8));
    if (response.statusCode >= 400) {
      throw ImportException(
        'Request failed with HTTP ${response.statusCode}',
      );
    }
    return response;
  }

  void dispose() {
    _client.close();
  }
}
