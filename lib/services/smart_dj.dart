import '../models/track.dart';
import '../services/extractor_service.dart';
import '../services/history_manager.dart';

/// Smart DJ — learns what you like, auto-adds recommendations to queue.
///
/// RULES:
/// - User's songs ALWAYS come first in queue (enforced by the queue UI).
/// - When queue has ONLY 2 items left → auto-add 3–5 recommendations at the END.
/// - Label recommendations: "✨ Suggested" so user can tell which is which.
/// - Never add duplicates — check history + current queue first.
/// - If user skips a recommended song → don't suggest similar tracks next time.
class SmartDJ {
  SmartDJ({
    required this.extractor,
    required this.history,
  });

  final ExtractorService extractor;
  final HistoryManager history;

  /// PRIMARY: YouTube Music "Related Songs"/Radio via getRelatedItems.
  /// FALLBACK: same artist via getSameArtist.
  /// AVOID: artists the user frequently skips (disliked).
  Future<List<Track>> recommendationsFor(
    Track track, {
    required List<Track> currentQueue,
    int count = 4,
  }) async {
    final historyList = await history.getHistory();
    final historyIds = historyList.map((e) => e.id).toSet();
    final queueIds = currentQueue.map((t) => t.id).toSet();

    List<Track> candidates = [];

    // 1. PRIMARY: related songs (YouTube Music Related / Radio).
    try {
      candidates = await extractor.getRelatedItems(track, limit: count * 2);
    } catch (_) {
      candidates = [];
    }

    // 2. FALLBACK: same artist → real search results.
    if (candidates.isEmpty) {
      try {
        candidates = await extractor.getSameArtist(track, limit: count * 2);
      } catch (_) {
        candidates = [];
      }
    }

    // Filter out disliked artists, duplicates already in history or queue.
    final filtered = candidates.where((c) {
      if (historyIds.contains(c.id)) return false;
      if (queueIds.contains(c.id)) return false;
      // Avoid artists the user dislikes.
      // (checked asynchronously below; here we pre-filter disliked from history)
      return true;
    }).toList();

    // Remove any candidate whose artist is disliked.
    final safe = <Track>[];
    for (final c in filtered) {
      final disliked = await history.isDisliked(c.artist);
      if (!disliked) safe.add(c);
    }

    // Mark as suggested and cap count.
    final result = safe.take(count).map((t) {
      final copy = Track(
        id: t.id,
        source: t.source,
        title: t.title,
        artist: t.artist,
        artworkUrl: t.artworkUrl,
        streamUrl: t.streamUrl,
        duration: t.duration,
        isSuggested: true,
      );
      return copy;
    }).toList();

    return result;
  }

  /// Whether Smart DJ should auto-add recommendations (queue at threshold).
  bool shouldAutoAdd(int queueLength) => queueLength <= 2;

  /// Called when a recommended track is skipped → record dislike so we
  /// don't suggest similar tracks next time.
  Future<void> noteRecommendedSkipped(Track track, {double listenPercent = 0.0}) async {
    await history.recordPlay(
      trackId: track.id,
      title: track.title,
      artist: track.artist,
      source: track.source,
      listenPercent: listenPercent,
      completedPlay: false,
    );
  }
}
