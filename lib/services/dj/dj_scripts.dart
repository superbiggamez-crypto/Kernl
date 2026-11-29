import 'dart:math';

/// Offline/scripted DJ lines. Lines are randomized and never repeat
/// consecutively within the same category.
class DjScripts {
  static const _greetings = [
    'Good morning. Let’s ease into it.',
    'Good afternoon. Time for a good run.',
    'Good evening. Let’s unwind with some music.',
    'Late night? Let’s keep it smooth.',
  ];
  static const _intros = [
    'Kernl DJ online. I’ll take it from here.',
    'Kernl DJ here. Let’s find your groove.',
    'Alright, let’s build a set around what you love.',
  ];
  static const _stationIds = [
    'You’re listening to Kernl DJ. Your music, your way.',
    'This is Kernl DJ. No ads, just the music.',
    'Kernl DJ on the mix.',
  ];
  static const _fallbacks = [
    'I need the AI connection for that one.',
    'I can handle that locally. AI DJ is offline right now.',
    'Let me stick to what I know while we’re offline.',
  ];

  final Random _random;
  final Map<String, String> _last = {};

  DjScripts({Random? random}) : _random = random ?? Random();

  String greeting({DateTime? now}) {
    final hour = (now ?? DateTime.now()).hour;
    if (hour < 12) return _pick('greeting', _greetings.take(1).toList());
    if (hour < 18) return _pick('greeting', _greetings.skip(1).take(1).toList());
    return _pick('greeting', _greetings.skip(2).toList());
  }

  String intro() => _pick('intro', _intros);
  String stationId() => _pick('station', _stationIds);
  String fallback() => _pick('fallback', _fallbacks);

  String upNext(String title, String artist) => _pick('upNext', [
        'Up next: $title by $artist.',
        'Coming up next: $title by $artist.',
        'Next on Kernl DJ: $title, $artist.',
      ]);

  String playingNow(String title, String artist) =>
      'Now playing: $title by $artist.';

  String moreLikeThis() => _pick('more', [
        'Got it. More like this coming up.',
        'On it. More of that sound.',
      ]);

  String chill() => _pick('chill', [
        'Got it. Let’s chill things down.',
        'Chill mode. Smooth sailing ahead.',
      ]);

  String hype() => _pick('hype', [
        'Let’s turn it up.',
        'Higher energy coming right up.',
      ]);

  String throwbacks() => _pick('throwbacks', [
        'Throwbacks it is. Let’s go back in time.',
        'Classics coming up.',
      ]);

  String surprise() => _pick('surprise', [
        'Surprise me. I like that.',
        'Let’s try something unexpected.',
      ]);

  String skipArtist(String artist) =>
      'No more $artist for now, as requested.';

  String queued(String title) => 'Queued: $title · up next.';

  String gotIt() => _pick('gotIt', [
        'Got it.',
        'On it.',
        'Right away.',
      ]);

  String noMatch(String query) =>
      'I couldn\'t find anything like "$query". Try something else.';

  String _pick(String key, List<String> options) {
    if (options.isEmpty) return '';
    var pool = options;
    final previous = _last[key];
    if (previous != null && options.length > 1) {
      pool = options.where((e) => e != previous).toList();
    }
    final picked = pool[_random.nextInt(pool.length)];
    _last[key] = picked;
    return picked;
  }
}
