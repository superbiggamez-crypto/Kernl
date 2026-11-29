import 'package:flutter/foundation.dart';

import '../../models/track.dart';
import '../extractor_service.dart';
import '../reco/candidate_source.dart';
import '../reco/listening_log.dart';
import '../reco/ranker.dart';
import '../reco/taste_profile.dart';
import 'dj_config.dart';

Map<String, dynamic> _candidateToMap(CandidateTrack candidate) =>
    <String, dynamic>{
      'track': candidate.track.toJson(),
      'score': candidate.score,
      'reason': candidate.reason,
      'source': candidate.source,
    };

CandidateTrack _candidateFromMap(Map<String, dynamic> map) => CandidateTrack(
      track: Track.fromJson(map['track'] as Map<String, dynamic>),
      score: (map['score'] as num?)?.toDouble() ?? 0,
      reason: map['reason'] as String? ?? '',
      source: map['source'] as String? ?? 'youtube',
    );

/// Seeded in-memory store used inside the ranking isolate. No plugin channels
/// are available there, so the event snapshot is passed in from the UI isolate.
class _SeededListeningStore extends InMemoryListeningEventStore {
  _SeededListeningStore(List<Map<String, dynamic>> events) {
    for (final json in events) {
      // insert() appends synchronously before its first await.
      insert(ListeningEvent.fromJson(json));
    }
  }
}

/// Top-level so `compute` can run it off the UI thread.
List<Map<String, dynamic>> _rankOnIsolate(List<Object?> args) {
  final candidateMaps = (args[0] as List).cast<Map<String, dynamic>>();
  final seed = Track.fromJson(args[1] as Map<String, dynamic>);
  final eventMaps = (args[2] as List).cast<Map<String, dynamic>>();
  final explorationShare = (args[3] as num?)?.toDouble() ?? 0.2;

  final log = ListeningLog.withStore(_SeededListeningStore(eventMaps));
  final ranker = StreamRanker(
    taste: TasteProfile(log: log),
    config: RecoConfig(explorationShare: explorationShare),
  );
  final candidates = candidateMaps.map(_candidateFromMap).toList();
  return ranker
      .rankCandidates(candidates, seed)
      .map(_candidateToMap)
      .toList();
}

/// Produces the ranked candidate pool included in every DJ context message.
/// Ranking runs on a background isolate; only network fan-out and final
/// filtering happen on the UI isolate.
class DjCandidateProvider {
  DjCandidateProvider(this.extractor, {DjConfig? config}) : _config = config;

  final ExtractorService extractor;
  final DjConfig? _config;
  final StreamRanker _fallbackRanker = StreamRanker();

  Future<List<CandidateTrack>> candidatesFor(
    Track seed, {
    int limit = 40,
  }) async {
    // Keep recommendation IDs aligned with sources the playback resolver can
    // play; Deezer results are metadata-only in this app.
    final sources = <CandidateSource>[
      YouTubeCandidateSource(extractor),
    ];
    final results = await Future.wait(
      sources.map(
        (s) => s.candidates(
          seedTrackId: seed.id,
          seedTitle: seed.title,
          seedArtist: seed.artist,
          seedSource: seed.source,
          limit: limit,
        ),
      ),
    );
    final all = <CandidateTrack>[];
    for (final list in results) {
      all.addAll(list);
    }
    if (all.isEmpty) return const <CandidateTrack>[];

    List<CandidateTrack> ranked;
    try {
      await ListeningLog.instance.init();
      final maps = await compute<List<Object?>, List<Map<String, dynamic>>>(
        _rankOnIsolate,
        <Object?>[
          all.map(_candidateToMap).toList(),
          seed.toJson(),
          ListeningLog.instance.events.map((e) => e.toJson()).toList(),
          _config?.discoveryShare ?? 0.2,
        ],
      );
      ranked = maps.map(_candidateFromMap).toList();
    } catch (_) {
      ranked = _fallbackRanker.rankCandidates(all, seed);
    }

    final recent = TasteProfile.instance.recentTrackIds.toSet();
    return ranked
        .where((c) => !recent.contains('${c.track.source}|${c.track.id}'))
        .take(limit)
        .toList();
  }
}
