enum OfflineDjIntent {
  play,
  skip,
  moreLikeThis,
  chill,
  hype,
  throwbacks,
  surprise,
  blockArtist,
  unknown,
}

class ParsedDjIntent {
  final OfflineDjIntent intent;
  final String query;

  const ParsedDjIntent(this.intent, {this.query = ''});
}

/// A tiny local intent parser used when no AI key or network is available.
class OfflineIntentParser {
  const OfflineIntentParser();

  ParsedDjIntent parse(String raw) {
    final text = raw.trim().toLowerCase();
    if (text.isEmpty) return const ParsedDjIntent(OfflineDjIntent.unknown);

    final match = RegExp(r'^(play|queue|put on)\s+(.+)$').firstMatch(text);
    if (match != null) {
      return ParsedDjIntent(
        OfflineDjIntent.play,
        query: _cleanQuery(match.group(2) ?? ''),
      );
    }
    if (text == 'skip this artist' || text == 'skip the artist') {
      return const ParsedDjIntent(OfflineDjIntent.blockArtist);
    }
    final namedArtist =
        RegExp(r'^(?:skip|avoid|block) artist\s+(.+)$').firstMatch(text);
    if (namedArtist != null) {
      return ParsedDjIntent(
        OfflineDjIntent.blockArtist,
        query: _cleanQuery(namedArtist.group(1) ?? ''),
      );
    }
    final artist = RegExp(r'^no more ([A-Za-z0-9 ._-]+)$').firstMatch(text);
    if (artist != null) {
      return ParsedDjIntent(
        OfflineDjIntent.blockArtist,
        query: _cleanQuery(artist.group(1) ?? ''),
      );
    }
    if (const {
      'skip',
      'skip it',
      'skip this',
      'skip this song',
      'skip this track',
      'skip current',
      'skip current song',
      'next',
      'next song',
      'next track',
    }.contains(text)) {
      return const ParsedDjIntent(OfflineDjIntent.skip);
    }
    if (text.contains('more like this') || text.contains('similar')) {
      return const ParsedDjIntent(OfflineDjIntent.moreLikeThis);
    }
    if (text.contains('throwback') || text.contains('classic')) {
      return const ParsedDjIntent(OfflineDjIntent.throwbacks);
    }
    if (text.contains('chill') ||
        text.contains('calm') ||
        text.contains('study')) {
      return const ParsedDjIntent(OfflineDjIntent.chill);
    }
    if (text.contains('hype') ||
        text.contains('energy') ||
        text.contains('workout')) {
      return const ParsedDjIntent(OfflineDjIntent.hype);
    }
    if (text.contains('surprise')) {
      return const ParsedDjIntent(OfflineDjIntent.surprise);
    }
    return const ParsedDjIntent(OfflineDjIntent.unknown);
  }

  String _cleanQuery(String value) => value
      .replaceFirst(RegExp(r'\bby\b'), '')
      .replaceFirst(RegExp(r'\b(today|tonight|now)\b'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}
