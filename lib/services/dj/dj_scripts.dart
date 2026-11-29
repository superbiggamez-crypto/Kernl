import 'dart:math';

/// Offline/scripted DJ lines. Lines are randomized and never repeat
/// consecutively within the same category.
class DjScripts {
  static const _greetings = [
    'Starting your queue.',
    'Playing something familiar.',
    'Picking up where you left off.',
    'Starting quiet.',
  ];
  static const _intros = [
    'I’ll handle the queue.',
    'Picking tracks from your history.',
    'Starting your set.',
  ];
  static const _stationIds = [
    'Here’s the next one.',
    'Your next tracks are ready.',
    'Continuing your queue.',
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
        'Next: $title by $artist.',
        'After this: $title — $artist.',
        'Up next: $title.',
      ]);

  String playingNow(String title, String artist) =>
      'Now playing: $title by $artist.';

  String moreLikeThis() => _pick('more', [
        'Adding similar tracks.',
        'More like this queued.',
      ]);

  String chill() => _pick('chill', [
        'Adding slower tracks.',
        'Chill tracks queued.',
      ]);

  String hype() => _pick('hype', [
        'Adding higher-energy tracks.',
        'Energy increased.',
      ]);

  String throwbacks() => _pick('throwbacks', [
        'Adding older tracks.',
        'Classics queued.',
      ]);

  String surprise() => _pick('surprise', [
        'Adding something different.',
        'Trying a new track.',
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
