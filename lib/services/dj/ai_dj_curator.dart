import '../../models/track.dart';
import '../extractor_service.dart';
import '../reco/queue_curator.dart';
import 'dj_config.dart';
import 'dj_context.dart';
import 'dj_memory.dart';
import 'dj_prompts.dart';
import 'nim_client.dart';
import 'offline_intent_parser.dart';

/// Uses NIM tools to curate a segment, falling back to the section I
/// rule-based curator on any failure, timeout, or invalid output.
class AiDjCurator implements QueueCurator {
  AiDjCurator({
    required this.extractor,
    required this.nim,
    required this.config,
    required this.memory,
    QueueCurator? fallback,
  }) : _fallback = fallback ?? RuleBasedCurator(extractor);

  final ExtractorService extractor;
  final NimClient nim;
  final DjConfig config;
  final DjMemory memory;
  final QueueCurator _fallback;

  QueueCurator get fallback => _fallback;

  @override
  Future<CuratedSegment?> curateNext(CurationContext context) =>
      nextSegment(context);

  @override
  Future<CuratedSegment?> nextSegment(CurationContext ctx) async {
    if (!nim.hasKey || ctx is! DjCurationContext) {
      return _fallback.nextSegment(ctx);
    }

    final messages = <Map<String, dynamic>>[
      {'role': 'system', 'content': djSystemPrompt},
      {'role': 'user', 'content': _contextJson(ctx)},
      if (memory.memoryBlock().isNotEmpty)
        {'role': 'user', 'content': memory.memoryBlock()},
    ];

    final effects = <String, dynamic>{};
    final selected = <Track>[];
    final reasons = <String, String>{};
    final transitions = <String>[];
    final explicitRequest =
        ctx.userMessage != null && ctx.userMessage!.trim().isNotEmpty;

    final loop = await nim.runToolLoop(
      messages: messages,
      executeTool: (call) async {
        switch (call.name) {
          case 'queue_tracks':
            final picks = call.arguments['picks'] as List<dynamic>? ?? const [];
            for (final raw in picks.take(5)) {
              if (raw is! Map<String, dynamic>) continue;
              final track = await _resolvePick(raw, ctx);
              if (track == null) continue;
              if (!explicitRequest && ctx.recentIds.contains(_key(track))) {
                continue;
              }
              if (_sameArtistCount(selected, track) >= 2) {
                continue;
              }
              if (selected.contains(track)) continue;
              selected.add(track);
              final reason = cleanText(
                raw['reason']?.toString() ?? 'DJ pick',
                maxWords: 12,
                maxChars: 80,
              );
              reasons[track.id] = reason;
              final transition = raw['transition']?.toString();
              if (transition != null &&
                  [
                    'crossfade',
                    'quick_blend',
                    'fade_out_in',
                    'talk_over',
                  ].contains(transition)) {
                transitions.add(transition);
              }
            }
            return {
              'ok': true,
              'accepted': selected.length,
              'message': selected.isEmpty
                  ? 'No valid picks. Try search_catalog.'
                  : 'Queued ${selected.length} track(s).',
            };

          case 'queue_vibe':
            final rawQuery = call.arguments['query']?.toString().trim() ?? '';
            final query = cleanText(rawQuery, maxWords: 12, maxChars: 80);
            final rawCount = call.arguments['count'];
            final count = rawCount is num ? rawCount.toInt().clamp(1, 5) : 3;
            final reason = cleanText(
              call.arguments['reason']?.toString() ?? 'For this vibe',
              maxWords: 12,
              maxChars: 80,
            );
            final transition = call.arguments['transition']?.toString();
            if (transition != null &&
                const {
                  'crossfade',
                  'quick_blend',
                  'fade_out_in',
                  'talk_over',
                  'cut',
                }.contains(transition)) {
              transitions.add(transition);
            }
            if (query.isEmpty) {
              return {'ok': false, 'queued': 0, 'error': 'empty_query'};
            }
            final results = await extractor.search(query);
            for (final track in results) {
              if (selected.length >= count) break;
              if (!explicitRequest && ctx.recentIds.contains(_key(track))) {
                continue;
              }
              if (_sameArtistCount(selected, track) >= 2) continue;
              if (selected.contains(track)) continue;
              selected.add(track);
              reasons[track.id] = reason;
            }
            return {
              'ok': selected.isNotEmpty,
              'queued': selected.length,
              'message': selected.isEmpty
                  ? 'No songs found for "$query".'
                  : 'Queued ${selected.length} song(s) for "$query".',
            };

          case 'search_catalog':
            final query = call.arguments['query']?.toString().trim() ?? '';
            final limit = (call.arguments['limit'] as num?)?.toInt() ?? 5;
            if (query.isEmpty) return {'ok': false, 'results': []};
            final results = await extractor.search(query);
            return {
              'ok': results.isNotEmpty,
              'results': results
                  .take(limit.clamp(1, 10))
                  .map((t) => {
                        'id': t.id,
                        'title': t.displayTitle,
                        'artist': t.displayArtist,
                        'durationSeconds': t.duration.inSeconds,
                      })
                  .toList(),
            };

          case 'say':
            final text = cleanText(call.arguments['text']?.toString() ?? '');
            if (text.isNotEmpty) effects['say'] = text;
            return {'ok': text.isNotEmpty};

          case 'set_vibe':
            if (!explicitRequest) {
              return {'ok': false, 'error': 'requires_explicit_request'};
            }
            final rawEnergy = call.arguments['energy'];
            final energy =
                rawEnergy is num ? rawEnergy.round().clamp(1, 10) : 5;
            final mood = cleanText(
              call.arguments['mood']?.toString() ?? '',
              maxWords: 4,
              maxChars: 30,
            );
            final rawTempo = call.arguments['tempo']?.toString() ?? 'same';
            final tempo = const {'slower', 'same', 'faster'}.contains(rawTempo)
                ? rawTempo
                : 'same';
            final vibe = <String, dynamic>{
              'energy': energy,
              'mood': mood,
              'tempo': tempo,
            };
            memory.setPreference('vibe_energy', '$energy');
            memory.setPreference('vibe_mood', mood);
            memory.setPreference('vibe_tempo', tempo);
            effects['vibe'] = vibe;
            return {'ok': true, 'vibe': vibe};

          case 'skip_current':
            final allowed = explicitRequest &&
                const OfflineIntentParser().parse(ctx.userMessage!).intent ==
                    OfflineDjIntent.skip;
            effects['skip'] = allowed;
            return {'ok': allowed};

          case 'remember_note':
            final note = cleanText(
              call.arguments['note']?.toString() ?? '',
              maxWords: 20,
              maxChars: 120,
            );
            final allowed = explicitRequest &&
                ctx.userMessage!.toLowerCase().contains('remember');
            if (allowed && note.isNotEmpty) memory.addNote(note);
            effects['note'] = allowed ? note : '';
            return {'ok': allowed && note.isNotEmpty};

          case 'reply':
            final text = cleanText(call.arguments['text']?.toString() ?? '');
            if (text.isNotEmpty) effects['reply'] = text;
            return {'ok': text.isNotEmpty};

          default:
            return {'ok': false, 'error': 'unknown_tool'};
        }
      },
    );

    final finalText = cleanText(loop.finalText ?? '');
    if (finalText.isNotEmpty) {
      effects.putIfAbsent('reply', () => finalText);
    }

    final userFacingText =
        effects['reply']?.toString() ?? effects['say']?.toString();
    if (explicitRequest &&
        selected.isEmpty &&
        ((userFacingText?.isNotEmpty ?? false) || effects['skip'] == true)) {
      return CuratedSegment(
        tracks: const <Track>[],
        introText: userFacingText ?? '',
        reasons: const <String, String>{},
        metadata: Map.unmodifiable({
          ...effects,
          'usedFallback': loop.fellBack,
          'usage': loop.usage,
        }),
      );
    }

    if (loop.fellBack || selected.isEmpty) {
      final fallbackSegment = await _fallback.nextSegment(ctx);
      if (fallbackSegment == null) {
        if (effects.isEmpty) return null;
        return CuratedSegment(
          tracks: const <Track>[],
          introText:
              effects['reply']?.toString() ?? effects['say']?.toString() ?? '',
          reasons: const <String, String>{},
          metadata: Map.unmodifiable({
            ...effects,
            'usedFallback': true,
            'usage': loop.usage,
          }),
        );
      }
      return CuratedSegment(
        tracks: fallbackSegment.tracks,
        introText: effects['reply']?.toString() ??
            effects['say']?.toString() ??
            fallbackSegment.introText,
        reasons: fallbackSegment.reasons,
        metadata: {
          ...fallbackSegment.metadata,
          ...effects,
          'usedFallback': true,
          'usage': loop.usage,
        },
      );
    }

    // Top up with rule-based tracks when the model returned too few picks.
    if (selected.length < 2) {
      final extra = await _fallback.nextSegment(ctx);
      for (final track in extra?.tracks ?? const <Track>[]) {
        if (!selected.contains(track) && !ctx.recentIds.contains(_key(track))) {
          selected.add(track);
          reasons.putIfAbsent(track.id, () => 'Keeps the set moving');
        }
      }
    }

    effects
      ..['usedFallback'] = false
      ..['transitions'] = transitions
      ..['usage'] = loop.usage;
    final reply = effects['reply']?.toString();
    final say = effects['say']?.toString();

    return CuratedSegment(
      tracks: selected.take(5).toList(),
      introText: reply ?? say ?? reasons[selected.first.id],
      reasons: Map.unmodifiable(reasons),
      metadata: Map.unmodifiable(effects),
    );
  }

  String _contextJson(DjCurationContext ctx) {
    final now = ctx.now;
    return buildDjContextMessage(
      now: {
        'local_time':
            '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}',
        'weekday': now.weekday,
        'part_of_day': now.hour < 12
            ? 'morning'
            : now.hour < 18
                ? 'afternoon'
                : 'evening',
      },
      nowPlaying: {
        'title': ctx.currentTrack.displayTitle,
        'artist': ctx.currentTrack.displayArtist,
      },
      recent: ctx.recentHistory
          .take(15)
          .map((t) => {
                'title': t.displayTitle,
                'artist': t.displayArtist,
              })
          .toList(),
      taste: {
        'discovery_share': config.discoveryShare,
        'notes': ctx.notes,
        'vibe': ctx.sessionVibe ?? const {},
      },
      setSoFar: ctx.queue
          .take(20)
          .map((t) => {'title': t.displayTitle, 'artist': t.displayArtist})
          .toList(),
      candidates: ctx.candidates
          .take(40)
          .map((c) => {
                'id': '${c.track.source}|${c.track.id}',
                'title': c.track.displayTitle,
                'artist': c.track.displayArtist,
                'durationSeconds': c.track.duration.inSeconds,
                'tags': [c.score >= 0.7 ? 'familiar' : 'new'],
                'reason': c.reason,
              })
          .toList(),
      userMessage: ctx.userMessage,
      memorySummary: ctx.memorySummary,
      notes: ctx.notes,
    );
  }

  Future<Track?> _resolvePick(
    Map<String, dynamic> pick,
    DjCurationContext ctx,
  ) async {
    final candidateId = pick['candidate_id']?.toString();
    if (candidateId != null && candidateId.isNotEmpty) {
      for (final candidate in ctx.candidates) {
        if (_key(candidate.track) == candidateId) return candidate.track;
      }
      return null;
    }

    final query = pick['search_query']?.toString().trim() ?? '';
    if (query.isEmpty) return null;
    final results = await extractor.search(query);
    return results.isEmpty ? null : results.first;
  }

  static String _key(Track track) => '${track.source}|${track.id}';

  static int _sameArtistCount(List<Track> tracks, Track track) => tracks
      .where((t) => t.artist.toLowerCase() == track.artist.toLowerCase())
      .length;

  /// Strips markdown/emoji, keeps at most two sentences and [maxWords] words.
  static String cleanText(
    String raw, {
    int maxWords = 30,
    int maxChars = 240,
  }) {
    var text = raw.trim();
    text = text.replaceAllMapped(
      RegExp(r'([*_`~>#\[\]])'),
      (_) => '',
    );
    text = text.replaceAll(
        RegExp(r'[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}]', unicode: true), '');
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isEmpty) return '';

    final sentenceEnd = RegExp(r'(?<=[.!?])\s+').firstMatch(text);
    if (sentenceEnd != null) {
      final second = RegExp(r'(?<=[.!?])\s+').firstMatch(
        text.substring(sentenceEnd.end),
      );
      if (second != null) {
        text = text.substring(0, sentenceEnd.end + second.start);
      }
    }

    final words = text.split(' ').where((w) => w.isNotEmpty).toList();
    if (words.length > maxWords) text = words.take(maxWords).join(' ');
    if (text.length > maxChars) text = text.substring(0, maxChars).trimRight();
    return text;
  }
}
