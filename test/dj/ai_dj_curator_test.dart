import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:kernl/models/track.dart';
import 'package:kernl/services/dj/ai_dj_curator.dart';
import 'package:kernl/services/dj/dj_config.dart';
import 'package:kernl/services/dj/dj_context.dart';
import 'package:kernl/services/dj/dj_memory.dart';
import 'package:kernl/services/dj/dj_secret_service.dart';
import 'package:kernl/services/dj/nim_client.dart';
import 'package:kernl/services/extractor_service.dart';
import 'package:kernl/services/reco/candidate_source.dart';
import 'package:kernl/services/reco/queue_curator.dart';
import 'support/fake_http_client.dart';

class _Secrets extends DjSecretService {
  @override
  bool get hasKey => true;
  @override
  String? get effectiveKey => 'unit-test-key';
  @override
  Future<void> load() async {}
}

class _FakeNim extends NimClient {
  _FakeNim(this.result)
      : super(
          client: http.Client(),
          secrets: _Secrets(),
          config: DjConfig(),
        );

  final NimToolLoopResult result;
  int calls = 0;

  @override
  bool get hasKey => true;

  @override
  Future<NimToolLoopResult> runToolLoop({
    required List<Map<String, dynamic>> messages,
    required Future<Map<String, dynamic>> Function(NimToolCall call)
        executeTool,
    int maxRounds = 5,
  }) async {
    calls++;
    for (final call in result.toolCalls) {
      await executeTool(call);
    }
    return result;
  }
}

class _FakeFallback implements QueueCurator {
  @override
  Future<CuratedSegment?> curateNext(CurationContext context) async => _segment;

  @override
  Future<CuratedSegment?> nextSegment(CurationContext ctx) async => _segment;

  final _segment = CuratedSegment(
    tracks: [
      const Track(
        id: 'fallback',
        source: 'local',
        title: 'Fallback track',
        artist: 'Fallback artist',
        duration: Duration(minutes: 3),
      )
    ],
    introText: 'Rule-based fallback',
    reasons: {'fallback': 'Fallback'},
  );
}

class _SearchExtractor extends ExtractorService {
  _SearchExtractor(this.results) : super(client: http.Client());

  final List<Track> results;

  @override
  Future<List<Track>> search(
    String query, {
    String source = 'all',
    SearchSession? session,
  }) async =>
      results;
}

Track _track(String id, String artist) => Track(
      id: id,
      source: 'local',
      title: 'Track $id',
      artist: artist,
      duration: const Duration(minutes: 3),
    );

NimToolCall _queueCall(List<Map<String, dynamic>> picks) => NimToolCall(
      id: 'call_queue',
      name: 'queue_tracks',
      arguments: {'picks': picks},
    );

NimToolCall _vibeCall(String query, {String? transition}) => NimToolCall(
      id: 'call_vibe',
      name: 'queue_vibe',
      arguments: {
        'query': query,
        'count': 2,
        if (transition != null) 'transition': transition,
      },
    );

NimToolCall _skipCall() => const NimToolCall(
      id: 'call_skip',
      name: 'skip_current',
      arguments: {'reason': 'The listener asked to skip.'},
    );

NimToolCall _setVibeCall({
  Object? energy = 8,
  String mood = 'focused and energetic',
  String tempo = 'faster',
}) =>
    NimToolCall(
      id: 'call_vibe',
      name: 'set_vibe',
      arguments: {'energy': energy, 'mood': mood, 'tempo': tempo},
    );

DjCurationContext _context({
  required List<CandidateTrack> candidates,
  List<String> recentIds = const [],
  String? userMessage,
}) {
  final current = _track('current', 'Current artist');
  return DjCurationContext(
    currentTrack: current,
    queue: const [],
    recentHistory: const [],
    now: DateTime(2026, 11, 29, 20),
    timeOfDay: 20,
    weekday: 6,
    userMessage: userMessage,
    candidates: candidates,
    recentIds: recentIds,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  AiDjCurator curatorFor(NimClient nim, {ExtractorService? extractor}) =>
      AiDjCurator(
        extractor:
            extractor ?? ExtractorService(client: FakeHttpClient(const [])),
        nim: nim,
        config: DjConfig(),
        memory: DjMemory(),
        fallback: _FakeFallback(),
      );

  test('accepts valid candidate ids and cleans reasons', () async {
    final a = _track('a', 'Artist A');
    final b = _track('b', 'Artist B');
    final context = _context(
      candidates: [
        CandidateTrack(
          track: a,
          score: 0.9,
          reason: 'familiar',
          source: 'local',
        ),
        CandidateTrack(
          track: b,
          score: 0.8,
          reason: 'new',
          source: 'local',
        ),
      ],
    );
    final nim = _FakeNim(
      NimToolLoopResult(
        toolCalls: [
          _queueCall([
            {
              'candidate_id': 'local|a',
              'reason': '**Because you like Artist A** 😀 Second line.',
            },
            {'candidate_id': 'local|b', 'reason': 'A new sound.'},
          ])
        ],
      ),
    );

    final segment = await curatorFor(nim).nextSegment(context);

    expect(segment, isNotNull);
    expect(segment!.tracks.map((t) => t.id), ['a', 'b']);
    expect(segment.reasons['a'], isNot(contains('*')));
    expect(segment.reasons['a'], isNot(contains('😀')));
    expect(segment.metadata['usedFallback'], isFalse);
  });

  test('drops last-50 repeats unless explicitly requested', () async {
    final a = _track('a', 'Artist A');
    final b = _track('b', 'Artist B');
    final candidates = [
      CandidateTrack(track: a, score: 0.9, reason: 'x', source: 'local'),
      CandidateTrack(track: b, score: 0.8, reason: 'y', source: 'local'),
    ];

    final auto = await curatorFor(
      _FakeNim(NimToolLoopResult(toolCalls: [
        _queueCall([
          {'candidate_id': 'local|a'},
          {'candidate_id': 'local|b'},
        ])
      ])),
    ).nextSegment(_context(candidates: candidates, recentIds: ['local|a']));

    expect(auto!.tracks.map((t) => t.id).first, 'b');
    expect(auto.tracks.map((t) => t.id), contains('fallback'));

    final explicit = await curatorFor(
      _FakeNim(NimToolLoopResult(toolCalls: [
        _queueCall([
          {'candidate_id': 'local|a'},
          {'candidate_id': 'local|b'},
        ])
      ])),
    ).nextSegment(_context(
      candidates: candidates,
      recentIds: ['local|a'],
      userMessage: 'play Track a again',
    ));

    expect(explicit!.tracks.map((t) => t.id), ['a', 'b']);
  });

  test('caps same-artist picks at two', () async {
    final candidates = List.generate(
      4,
      (i) => CandidateTrack(
        track: _track('t$i', 'Same artist'),
        score: 0.8,
        reason: 'x',
        source: 'local',
      ),
    );
    final segment = await curatorFor(
      _FakeNim(NimToolLoopResult(toolCalls: [
        _queueCall([
          for (final c in candidates) {'candidate_id': 'local|${c.track.id}'},
        ])
      ])),
    ).nextSegment(_context(candidates: candidates));

    expect(segment!.tracks, hasLength(2));
  });

  test('queue_vibe tool turns a mood into queued songs', () async {
    final nim = _FakeNim(
      NimToolLoopResult(
        toolCalls: [
          _vibeCall('keep that energy up', transition: 'quick_blend'),
        ],
      ),
    );
    final segment = await curatorFor(
      nim,
      extractor: _SearchExtractor([
        _track('v1', 'Vibe Artist'),
        _track('v2', 'Other Artist'),
      ]),
    ).nextSegment(_context(candidates: const []));

    expect(segment, isNotNull);
    expect(segment!.tracks.map((t) => t.id), ['v1', 'v2']);
    expect(segment.metadata['usedFallback'], isFalse);
    expect(segment.tracks, hasLength(2));
    expect(segment.metadata['transitions'], contains('quick_blend'));
  });

  test('uses rule-based fallback when NIM fails', () async {
    final nim = _FakeNim(NimToolLoopResult(fellBack: true));
    final segment =
        await curatorFor(nim).nextSegment(_context(candidates: const []));

    expect(segment?.tracks.single.id, 'fallback');
    expect(segment?.metadata['usedFallback'], isTrue);
  });

  test('keeps an authorized skip trackless instead of queuing fallback tracks',
      () async {
    final segment = await curatorFor(
      _FakeNim(NimToolLoopResult(toolCalls: [_skipCall()])),
    ).nextSegment(
      _context(candidates: const [], userMessage: 'skip this song'),
    );

    expect(segment, isNotNull);
    expect(segment!.metadata['skip'], isTrue);
    expect(segment.tracks, isEmpty);
    expect(segment.metadata['usedFallback'], isFalse);
  });

  test('does not interpret skip this artist as skipping the current track',
      () async {
    final segment = await curatorFor(
      _FakeNim(NimToolLoopResult(toolCalls: [_skipCall()])),
    ).nextSegment(
      _context(candidates: const [], userMessage: 'skip this artist'),
    );

    expect(segment, isNotNull);
    expect(segment!.metadata['skip'], isFalse);
    expect(segment.metadata['usedFallback'], isTrue);
  });

  test('preserves a normal assistant text response after the tool loop',
      () async {
    final segment = await curatorFor(
      _FakeNim(
        NimToolLoopResult(finalText: 'That song is by the current artist.'),
      ),
    ).nextSegment(_context(candidates: const []));

    expect(segment, isNotNull);
    expect(segment!.metadata['reply'], 'That song is by the current artist.');
    expect(segment.introText, 'That song is by the current artist.');
  });

  test('keeps explicit text-only replies from queuing unrelated fallback music',
      () async {
    final segment = await curatorFor(
      _FakeNim(
          NimToolLoopResult(finalText: 'That song is by the current artist.')),
    ).nextSegment(_context(
      candidates: const [],
      userMessage: 'Who is singing this song?',
    ));

    expect(segment, isNotNull);
    expect(segment!.tracks, isEmpty);
    expect(segment.metadata['reply'], 'That song is by the current artist.');
  });

  test('persists a validated vibe only for an explicit listener request',
      () async {
    final memory = DjMemory();
    final explicit = await AiDjCurator(
      extractor: ExtractorService(client: FakeHttpClient(const [])),
      nim: _FakeNim(NimToolLoopResult(
        toolCalls: [_setVibeCall(energy: 20, tempo: 'rapid')],
      )),
      config: DjConfig(),
      memory: memory,
      fallback: _FakeFallback(),
    ).nextSegment(_context(
      candidates: const [],
      userMessage: 'Make the next set more energetic.',
    ));

    expect(explicit!.metadata['vibe'], {
      'energy': 10,
      'mood': 'focused and energetic',
      'tempo': 'same',
    });
    expect(memory.sessionPreferences['vibe_energy'], '10');
    expect(memory.sessionPreferences['vibe_mood'], 'focused and energetic');
    expect(memory.sessionPreferences['vibe_tempo'], 'same');

    final automaticMemory = DjMemory();
    await AiDjCurator(
      extractor: ExtractorService(client: FakeHttpClient(const [])),
      nim: _FakeNim(NimToolLoopResult(toolCalls: [_setVibeCall()])),
      config: DjConfig(),
      memory: automaticMemory,
      fallback: _FakeFallback(),
    ).nextSegment(_context(candidates: const []));

    expect(automaticMemory.sessionPreferences, isEmpty);
  });

  test('cleanText caps two sentences and thirty words', () {
    final text = '${List.filled(40, 'word').join(' ')}. Second! Third?';
    final clean = AiDjCurator.cleanText(text);
    expect(clean.split(' ').length, lessThanOrEqualTo(30));
    expect(clean, isNot(contains('Third')));
  });

  test('queue tool call arguments survive JSON encoding', () {
    final call = _queueCall([
      {'candidate_id': 'local|a', 'reason': 'Because you liked it.'},
    ]);
    expect(jsonDecode(jsonEncode(call.arguments))['picks'], hasLength(1));
  });
}
