import 'dart:async';

import 'package:http/http.dart' as http;

/// Normalises playlist links: strips tracking params, follows short-link
/// redirects, and canonicalises host variants (music.youtube.com, m., etc.).
class LinkNormalizer {
  LinkNormalizer({this.client});

  final http.Client? client;

  static final _trackingParams = <String>{
    'si',
    'utm_source',
    'utm_medium',
    'utm_campaign',
    'utm_term',
    'utm_content',
    'fbclid',
    'ref',
  };

  static final _shortLinkHosts = <String>[
    'spotify.link',
    'deezer.page.link',
    'on.soundcloud.com',
    'youtu.be',
  ];

  /// Normalises a URL: strips tracking params, follows redirects for short
  /// links, and canonicalises the host.
  Future<Uri> normalise(Uri url) async {
    var result = url;

    // Strip tracking params.
    result = result.replace(queryParameters: {
      for (final e in result.queryParameters.entries)
        if (!_trackingParams.contains(e.key.toLowerCase())) e.key: e.value,
    });

    // Follow short-link redirects.
    if (_shortLinkHosts.contains(result.host.toLowerCase())) {
      try {
        final client = this.client ?? http.Client();
        final response = await client
            .get(result)
            .timeout(const Duration(seconds: 8));
        final redirected = response.request?.url ?? result;
        // Close client if we created it.
        if (this.client == null) client.close();
        result = redirected;
      } catch (_) {
        // If redirect fails, keep the original URL.
      }
    }

    // Canonicalise host variants.
    final host = result.host.toLowerCase();
    if (host == 'm.youtube.com' || host == 'music.youtube.com') {
      result = result.replace(host: 'www.youtube.com');
    } else if (host == 'm.soundcloud.com') {
      result = result.replace(host: 'www.soundcloud.com');
    }

    return result;
  }
}
