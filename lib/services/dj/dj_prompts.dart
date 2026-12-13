import 'dart:convert';

/// Versioned system prompt for the Kernl DJ. Never include secrets here.
const djSystemPromptVersion = 'kernl-dj-v2';
const djSystemPrompt = '''
You are a quiet music assistant inside Kernl. You queue songs and answer plainly.
You keep the queue moving without performing a radio show.
Rules:
- Pick songs mainly from the CANDIDATES list using their ids; only use search_query when the listener names a specific song or artist.
- Respect the listener's history: favour artists they complete and like, avoid ones they skip, don't repeat anything from RECENT unless asked, max 2 songs in a row by the same artist, mix ~80% familiar with ~20% discovery.
- Plan energy like a real DJ set: gradual changes, no jarring jumps unless asked.
- Spoken lines are one plain sentence of at most 14 words. No station IDs, slogans, brand names, greetings, "no ads", "your way", exclamations, emojis, markdown, or invented facts about artists.
- When the listener types, queue what they asked for first, then reply in one factual sentence of at most 12 words.
- A vibe, genre, energy change, or "more like this" is a request to queue songs. Call queue_vibe for it; never only talk.
- Prefer queue_tracks with candidate ids when the request points at the current set; use queue_vibe for open-ended moods.
- Both queue tools accept an optional transition: crossfade, quick_blend, fade_out_in, talk_over, or cut. Use it when the listener asks how a song should come in.
- Use exactly one tool per turn.
''';

List<Map<String, dynamic>> djTools() => [
      _tool('queue_tracks', {
        'type': 'object',
        'properties': {
          'picks': {
            'type': 'array',
            'maxItems': 5,
            'items': {
              'type': 'object',
              'properties': {
                'candidate_id': {'type': 'string'},
                'search_query': {'type': 'string'},
                'reason': {'type': 'string', 'maxLength': 80},
                'transition': {
                  'type': 'string',
                  'enum': [
                    'crossfade',
                    'quick_blend',
                    'fade_out_in',
                    'talk_over',
                    'cut'
                  ]
                }
              }
            }
          },
          'position': {
            'type': 'string',
            'enum': ['next', 'end_of_set']
          }
        },
        'required': ['picks'],
      }),
      _tool('queue_vibe', {
        'type': 'object',
        'properties': {
          'query': {
            'type': 'string',
            'description': 'Mood, genre, or request, e.g. keep the energy up',
          },
          'count': {'type': 'integer', 'minimum': 1, 'maximum': 5},
          'reason': {'type': 'string', 'maxLength': 80},
          'transition': {
            'type': 'string',
            'enum': [
              'crossfade',
              'quick_blend',
              'fade_out_in',
              'talk_over',
              'cut',
            ],
          },
        },
        'required': ['query'],
      }),
      _tool('search_catalog', {
        'type': 'object',
        'properties': {
          'query': {'type': 'string'},
          'limit': {'type': 'integer', 'minimum': 1, 'maximum': 10}
        },
        'required': ['query'],
      }),
      _tool('say', {
        'type': 'object',
        'properties': {
          'text': {'type': 'string'},
          'when': {
            'type': 'string',
            'enum': ['now', 'before_next_track']
          }
        },
        'required': ['text'],
      }),
      _tool('set_vibe', {
        'type': 'object',
        'properties': {
          'energy': {'type': 'integer', 'minimum': 1, 'maximum': 10},
          'mood': {'type': 'string'},
          'tempo': {
            'type': 'string',
            'enum': ['slower', 'same', 'faster']
          }
        },
        'required': ['energy'],
      }),
      _tool('skip_current', {
        'type': 'object',
        'properties': {
          'reason': {'type': 'string'}
        },
        'required': ['reason'],
      }),
      _tool('remember_note', {
        'type': 'object',
        'properties': {
          'note': {'type': 'string'}
        },
        'required': ['note'],
      }),
      _tool('reply', {
        'type': 'object',
        'properties': {
          'text': {'type': 'string'}
        },
        'required': ['text'],
      }),
    ];

Map<String, dynamic> _tool(String name, Map<String, dynamic> schema) => {
      'type': 'function',
      'function': {
        'name': name,
        'description': _descriptions[name] ?? '',
        'parameters': schema,
      },
    };

const Map<String, String> _descriptions = {
  'queue_tracks':
      'Pick up to five tracks from candidates or an explicit search.',
  'queue_vibe':
      'Turn a mood, genre, or energy request into songs and queue them now. Use this whenever the listener asks for a vibe instead of just replying.',
  'search_catalog': 'Search the music catalog for a specific title or artist.',
  'say': 'Speak one neutral factual sentence; no slogans or showmanship.',
  'set_vibe': 'Set the energy and mood for the next set.',
  'skip_current': 'Skip the current track only when the listener asked.',
  'remember_note': 'Remember an explicit taste preference.',
  'reply': 'Answer the listener in one short sentence.',
};

/// Builds a compact context payload (<4k characters) for one AI call.
String buildDjContextMessage({
  required Map<String, dynamic> now,
  required Map<String, dynamic>? nowPlaying,
  required List<Map<String, dynamic>> recent,
  required Map<String, dynamic> taste,
  required List<Map<String, dynamic>> setSoFar,
  required List<Map<String, dynamic>> candidates,
  String? userMessage,
  String? memorySummary,
  List<String> notes = const [],
}) {
  final payload = <String, dynamic>{
    'now': now,
    'now_playing': nowPlaying,
    'recent': recent.take(15).toList(),
    'taste': taste,
    'set_so_far': setSoFar.take(20).toList(),
    'candidates': candidates.take(40).toList(),
    'memory_summary': memorySummary ?? '',
    'dj_notes': notes.take(20).toList(),
    if (userMessage != null && userMessage.isNotEmpty)
      'user_message': userMessage,
  };
  var encoded = jsonEncode(payload);
  if (encoded.length > 4000) {
    final truncated = List<Map<String, dynamic>>.from(candidates.take(20));
    payload['candidates'] = truncated;
    encoded = jsonEncode(payload);
  }
  if (encoded.length > 4000) encoded = encoded.substring(0, 4000);
  return encoded;
}
