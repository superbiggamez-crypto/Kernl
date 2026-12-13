/// Instant Invidious search with cancellation and an LRU query cache.
///
/// Uses [MultiTierInstanceManager.executeWithFailover] so a dead mirror never
/// stalls the search bar. Each new query cancels the previous in-flight
/// request, and recent queries are cached in memory for instant repeat searches.
library kernl.invidious_search_service;

import 'dart:collection';
import 'dart:convert';

import 'package:dio/dio.dart';

import 'extractor_service.dart';
import 'instance_manager.dart';
import '../models/track.dart';

const int _maxCachedQueries = 50;

class InvidiousSearchService {
  InvidiousSearchService(this._instanceManager);

  final MultiTierInstanceManager _instanceManager;

  final LinkedHashMap<String, List<Track>> _cache = LinkedHashMap<String, List<Track>>();
  CancelToken? _activeToken;

  /// Searches Invidious mirrors for [query]. Returns tracks in mirrored order.
  /// Passing [cancelToken] lets the caller abort a specific request; otherwise
  /// a new token is created and any previous search is cancelled.
  Future<List<Track>> search(String query, {CancelToken? cancelToken}) async {
    final key = query.trim().toLowerCase();
    if (key.isEmpty) return const <Track>[];

    // Instant repeat search.
    if (_cache.containsKey(key)) {
      _touch(key);
      return List<Track>.unmodifiable(_cache[key]!);
    }

    final token = cancelToken ?? CancelToken();
    _activeToken?.cancel('superseded by newer search');
    _activeToken = token;

    try {
      final tracks = await _instanceManager.executeWithFailover<List<Track>>(
        (base) async {
          final uri = Uri.parse(
            '$base/api/v1/search?q=${Uri.encodeComponent(query)}&type=video',
          );
          final response = await _instanceManager.dio.get(
            uri.toString(),
            cancelToken: token,
          );
          if (response.statusCode != 200) {
            throw Exception('Invidious search failed (HTTP ${response.statusCode})');
          }
          final body = response.data is String
              ? response.data
              : const JsonEncoder().convert(response.data);
          final items = parseYouTubeSearch(body);
          return items
              .map((item) => Track.fromInvidiousJson(item))
              .where((track) => track.id.isNotEmpty)
              .toList();
        },
        tier: InstanceTier.invidious,
        cancelToken: token,
      );

      _put(key, tracks);
      return tracks;
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) {
        return const <Track>[];
      }
      rethrow;
    } finally {
      if (_activeToken == token) {
        _activeToken = null;
      }
    }
  }

  /// Cancel the currently active search request, if any.
  void cancel() {
    _activeToken?.cancel('cancelled');
    _activeToken = null;
  }

  /// Drop the in-memory query cache.
  void clearCache() {
    _cache.clear();
  }

  void _put(String key, List<Track> tracks) {
    _cache.remove(key);
    _cache[key] = List<Track>.unmodifiable(tracks);
    while (_cache.length > _maxCachedQueries) {
      _cache.remove(_cache.keys.first);
    }
  }

  void _touch(String key) {
    final tracks = _cache.remove(key);
    if (tracks != null) {
      _cache[key] = tracks;
    }
  }
}
