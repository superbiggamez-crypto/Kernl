import '../reco/candidate_source.dart';
import '../reco/queue_curator.dart';

/// Extra DJ-specific data carried into [QueueCurator.nextSegment].
class DjCurationContext extends CurationContext {
  DjCurationContext({
    required super.currentTrack,
    required super.queue,
    required super.recentHistory,
    required super.now,
    required super.timeOfDay,
    required super.weekday,
    this.userMessage,
    this.candidates = const [],
    this.recentIds = const [],
    this.notes = const [],
    this.sessionVibe,
    this.memorySummary,
  });

  final String? userMessage;
  final List<CandidateTrack> candidates;
  final List<String> recentIds;
  final List<String> notes;
  final Map<String, dynamic>? sessionVibe;
  final String? memorySummary;
}
