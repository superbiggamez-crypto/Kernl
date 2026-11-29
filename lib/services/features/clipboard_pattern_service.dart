/// Pure-Dart recognition of clipboard contents KERNL can act on.
///
/// Recognises share links from Spotify, YouTube, SoundCloud, Deezer and Kernl
/// plus plain "Artist – Title" search queries. No platform channels or network
/// access are involved, so this service is safe to unit test and to call from
/// a clipboard watcher.
enum KernlClipboardKind {
  spotifyUrl,
  youtubeUrl,
  soundcloudUrl,
  deezerUrl,
  kernlUrl,
  artistTitleQuery,
  unknown,
}

/// A single clipboard recognition result.
class KernlClipboardMatch {
  final KernlClipboardKind kind;
  final String raw;
  final String? canonicalUrl;
  final String? artist;
  final String? title;
  final String? query;
  final String? source;

  const KernlClipboardMatch({
    required this.kind,
    required this.raw,
    this.canonicalUrl,
    this.artist,
    this.title,
    this.query,
    this.source,
  });

  bool get isUrl => canonicalUrl != null;
  bool get isQuery => kind == KernlClipboardKind.artistTitleQuery;
  bool get isKnown => kind != KernlClipboardKind.unknown;

  /// Stable identifier used by the import/search callers.
  String get sourceName => source ?? kind.name.replaceFirst(RegExp(r'Url$'), '');

  Map<String, dynamic> toJson() => <String, dynamic>{
        'kind': kind.name,
        'raw': raw,
        'canonicalUrl': canonicalUrl,
        'artist': artist,
        'title': title,
        'query': query,
        'source': source,
      };

  @override
  String toString() => 'KernlClipboardMatch(${toJson()})';
}

/// Detects supported URL patterns and artist/title text on the clipboard.
class ClipboardPatternService {
  static final ClipboardPatternService instance =
      ClipboardPatternService._();

  ClipboardPatternService._();

  /// Allows tests or callers to create an isolated recogniser.
  factory ClipboardPatternService() => ClipboardPatternService._();

  static const _spotifyHosts = <String>{
    'open.spotify.com',
    'www.spotify.com',
    'spotify.com',
    'spotify.link',
  };
  static const _youtubeHosts = <String>{
    'www.youtube.com',
    'youtube.com',
    'm.youtube.com',
    'music.youtube.com',
    'youtu.be',
  };
  static const _soundcloudHosts = <String>{
    'soundcloud.com',
    'www.soundcloud.com',
    'm.soundcloud.com',
    'on.soundcloud.com',
  };
  static const _deezerHosts = <String>{
    'deezer.com',
    'www.deezer.com',
    'm.deezer.com',
    'deezer.page.link',
    'deezer.io',
  };
  static const _kernlHosts = <String>{
    'kernl.app',
    'www.kernl.app',
    'app.kernl.app',
    'kernl.io',
    'www.kernl.io',
  };

  static const _urlSchemes = <String>{
    'http',
    'https',
    'spotify',
    'kernl',
    'youtube',
    'soundcloud',
    'deezer',
  };

  // Unicode en/em dash with optional spaces, or an ASCII hyphen with spaces.
  static final _artistTitlePattern =
      RegExp(r'^\s*(.+?)\s*(?:[–—]|\s+-\s+)\s*(.+?)\s*$');

  /// Recognises [text]. Returns [KernlClipboardKind.unknown] for empty or
  /// unsupported input rather than throwing.
  KernlClipboardMatch detect(String? text) {
    final raw = text?.trim() ?? '';
    if (raw.isEmpty) {
      return KernlClipboardMatch(kind: KernlClipboardKind.unknown, raw: raw);
    }

    final urlMatch = _detectUrl(raw);
    if (urlMatch != null) return urlMatch;

    return _detectArtistTitle(raw);
  }

  /// Alias kept for callers that prefer a verb-style name.
  KernlClipboardMatch detectClipboard(String? text) => detect(text);

  KernlClipboardMatch? _detectUrl(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null) return null;

    final scheme = uri.scheme.toLowerCase();
    if (!_urlSchemes.contains(scheme)) return null;

    final host = uri.host.toLowerCase();
    final KernlClipboardKind kind;
    final String source;

    if (scheme == 'kernl' || _kernlHosts.contains(host)) {
      kind = KernlClipboardKind.kernlUrl;
      source = 'kernl';
    } else if (scheme == 'spotify' || _spotifyHosts.contains(host)) {
      kind = KernlClipboardKind.spotifyUrl;
      source = 'spotify';
    } else if (scheme == 'youtube' || _youtubeHosts.contains(host)) {
      kind = KernlClipboardKind.youtubeUrl;
      source = 'youtube';
    } else if (scheme == 'soundcloud' || _soundcloudHosts.contains(host)) {
      kind = KernlClipboardKind.soundcloudUrl;
      source = 'soundcloud';
    } else if (scheme == 'deezer' || _deezerHosts.contains(host)) {
      kind = KernlClipboardKind.deezerUrl;
      source = 'deezer';
    } else {
      return null;
    }

    return KernlClipboardMatch(
      kind: kind,
      raw: raw,
      canonicalUrl: raw,
      source: source,
    );
  }

  KernlClipboardMatch _detectArtistTitle(String raw) {
    // Avoid treating a partially typed URL as a query.
    if (raw.toLowerCase().contains('http')) {
      return KernlClipboardMatch(kind: KernlClipboardKind.unknown, raw: raw);
    }

    final match = _artistTitlePattern.firstMatch(raw);
    if (match == null) {
      return KernlClipboardMatch(kind: KernlClipboardKind.unknown, raw: raw);
    }

    final artist = match.group(1)?.trim() ?? '';
    final title = match.group(2)?.trim() ?? '';
    if (artist.isEmpty || title.isEmpty) {
      return KernlClipboardMatch(kind: KernlClipboardKind.unknown, raw: raw);
    }

    return KernlClipboardMatch(
      kind: KernlClipboardKind.artistTitleQuery,
      raw: raw,
      artist: artist,
      title: title,
      query: '$artist $title',
      source: 'search',
    );
  }
}

/// Legacy top-level helper.
KernlClipboardMatch detectClipboardPattern(String? text) =>
    ClipboardPatternService.instance.detect(text);
