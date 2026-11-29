import '../../models/track.dart';
import '../extractor_service.dart';
import '../reco/candidate_source.dart';
import '../reco/ranker.dart';
import '../reco/taste_profile.dart';

/// Produces the ranked candidate pool included in every DJ context message.
class DjCandidateProvider {
  DjCandidateProvider(this.extractor);

  final ExtractorService extractor;
  final StreamRanker _ranker = StreamRanker();
  final TasteProfile _taste = TasteProfile.instance;

  Future<List<CandidateTrack>> candidatesFor(
    Track seed, {
    int limit = 40,
  }) async {
    final sources = <CandidateSource>[
      YouTubeCandidateSource(extractor),
      DeezerCandidateSource(),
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
    final ranked = _ranker.rankCandidates(all, seed);
    final recent = _taste.recentTrackIds.toSet();
    return ranked
        .where((c) => !recent.contains('${c.track.source}|${c.track.id}'))
        .take(limit)
        .toList();
  }
}
