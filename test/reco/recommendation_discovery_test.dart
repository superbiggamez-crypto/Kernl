import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kernl/models/track.dart';
import 'package:kernl/services/extractor_service.dart';
import 'package:kernl/services/reco/candidate_source.dart';
import 'package:kernl/services/reco/queue_curator.dart';

import 'support/reco_harness.dart';

void main() {
  test('same-song matching ignores upload labels and artist prefixes', () {
    final seed = Track(
      id: 'seed',
      source: 'youtube',
      title: 'Northern Lights (Official Audio)',
      artist: 'Aurora',
      duration: const Duration(minutes: 3),
    );
    final alternateUpload = Track(
      id: 'alternate',
      source: 'youtube',
      title: 'AURORA - Northern Lights [Official Video]',
      artist: 'Aurora',
      duration: const Duration(minutes: 3),
    );
    final differentSong = Track(
      id: 'different',
      source: 'youtube',
      title: 'Northern Sky',
      artist: 'Aurora',
      duration: const Duration(minutes: 3),
    );

    expect(isSameSong(seed, alternateUpload), isTrue);
    expect(isSameSong(seed, differentSong), isFalse);
  });

  test('curator does not select another upload of the current song', () async {
    final h = RecoHarness();
    final seed = h.track(
      'seed',
      artist: 'Aurora',
      title: 'Northern Lights (Official Audio)',
    );
    final alternate = h.candidate(
      'alternate-upload',
      artist: 'Aurora',
      title: 'AURORA - Northern Lights [Official Video]',
    );
    final different = h.candidate(
      'different-song',
      artist: 'Aurora',
      title: 'Runaway',
    );
    final recentlyPlayed = h.track(
      'recent',
      artist: 'Aurora',
      title: 'The River',
    );
    final recentAlternate = h.candidate(
      'recent-alternate',
      artist: 'Aurora',
      title: 'Aurora - The River [Official Audio]',
    );
    final curator = RuleBasedCurator(
      ExtractorService(),
      taste: h.taste,
      ranker: h.ranker,
      sources: <CandidateSource>[
        FakeCandidateSource([alternate, recentAlternate, different])
      ],
    );

    final segment = await curator.curateNext(
      CurationContext(
        currentTrack: seed,
        queue: const <Track>[],
        recentHistory: <Track>[recentlyPlayed],
        now: h.now,
        timeOfDay: h.now.hour,
        weekday: h.now.weekday - 1,
      ),
    );

    expect(segment!.tracks.map((track) => track.id), ['different-song']);
  });

  test('parses community playlist results and related video candidates', () {
    final playlists = parseYouTubePlaylists(jsonEncode([
      {
        'playlistId': 'PL123',
        'title': 'Dream pop favorites',
        'author': 'Listener',
        'videoCount': 42,
        'playlistThumbnail': 'https://example.test/cover.jpg',
      },
      {'title': 'Missing ID'},
    ]));
    final recommendations = parseYouTubeRecommendations(jsonEncode({
      'recommendedVideos': [
        {
          'videoId': 'song-1',
          'title': 'A different track',
          'author': 'Artist',
          'lengthSeconds': 180,
        },
        {'title': 'No ID'},
      ],
    }));

    expect(playlists, hasLength(1));
    expect(playlists.single.id, 'PL123');
    expect(playlists.single.videoCount, 42);
    expect(playlists.single.thumbnailUrl, 'https://example.test/cover.jpg');
    expect(recommendations, hasLength(1));
    expect(recommendations.first['videoId'], 'song-1');
    expect(recommendations.first['lengthSeconds'], 180);
  });

  test('related discovery asks YouTube for recommendations before searching',
      () async {
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      if (request.url.host == 'api.invidious.io') {
        return httpResponse('[]');
      }
      if (request.url.path.endsWith('/api/v1/videos/seed')) {
        return httpResponse(jsonEncode({
          'recommendedVideos': [
            {
              'videoId': 'related-song',
              'title': 'A different song',
              'author': 'An artist',
              'lengthSeconds': 180,
            },
          ],
        }));
      }
      return httpResponse('[]', statusCode: 404);
    });
    final extractor = ExtractorService(client: client);

    try {
      final related = await extractor.getRelated(
        Track(
          id: 'seed',
          source: 'youtube',
          title: 'Current song',
          artist: 'Current artist',
          duration: const Duration(minutes: 3),
        ),
      );

      expect(related.map((track) => track.id), ['related-song']);
      expect(
        requests.any((uri) => uri.path.endsWith('/api/v1/videos/seed')),
        isTrue,
      );
      expect(
          requests.any((uri) => uri.path.endsWith('/api/v1/search')), isFalse);
    } finally {
      extractor.dispose();
    }
  });
}

http.Response httpResponse(String body, {int statusCode = 200}) =>
    http.Response(body, statusCode);
