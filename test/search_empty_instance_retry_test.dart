import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kernl/services/extractor_service.dart';

void main() {
  test('search retries another instance after a successful empty response',
      () async {
    var searchRequests = 0;
    final searchedHosts = <String>[];
    final client = MockClient((request) async {
      if (request.url.host == 'api.invidious.io') {
        return http.Response('[]', 200);
      }
      if (request.url.path.endsWith('/api/v1/search')) {
        searchRequests++;
        searchedHosts.add(request.url.host);
        if (searchRequests == 1) return http.Response('[]', 200);
        return http.Response(
          jsonEncode([
            {
              'videoId': 'found-track',
              'title': 'The song I searched for',
              'authorName': 'An artist',
              'lengthSeconds': 180,
            },
          ]),
          200,
        );
      }
      return http.Response('[]', 404);
    });
    final extractor = ExtractorService(client: client);

    try {
      final results = await extractor.searchYouTubeMusic('specific song query');

      expect(results.map((track) => track.id), ['found-track']);
      expect(searchRequests, 2);
      expect(searchedHosts.toSet(), hasLength(2));
    } finally {
      extractor.dispose();
    }
  });

  test('search reports no results only when both instances return empty',
      () async {
    var searchRequests = 0;
    final client = MockClient((request) async {
      if (request.url.host == 'api.invidious.io') {
        return http.Response('[]', 200);
      }
      if (request.url.path.endsWith('/api/v1/search')) {
        searchRequests++;
        return http.Response('[]', 200);
      }
      return http.Response('[]', 404);
    });
    final extractor = ExtractorService(client: client);

    try {
      final results = await extractor.searchYouTubeMusic('no matching query');

      expect(results, isEmpty);
      expect(searchRequests, 2);
    } finally {
      extractor.dispose();
    }
  });
}
