// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import '../app_theme.dart';

/// Downscaled, disk-cached artwork. Images are decoded at the displayed size
/// so large CDN artwork never blows up memory.
class CachedArtwork extends StatefulWidget {
  final String? url;
  final double size;
  final double radius;
  final BoxFit fit;

  const CachedArtwork({
    super.key,
    required this.url,
    this.size = 48,
    this.radius = AppRadius.small,
    this.fit = BoxFit.cover,
  });

  @override
  State<CachedArtwork> createState() => _CachedArtworkState();
}

class _CachedArtworkState extends State<CachedArtwork> {
  Future<File>? _fileFuture;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant CachedArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) _load();
  }

  void _load() {
    final url = widget.url;
    _fileFuture = (url == null || url.isEmpty)
        ? null
        : DefaultCacheManager().getSingleFile(url);
  }

  @override
  Widget build(BuildContext context) {
    final placeholder = ClipRRect(
      borderRadius: BorderRadius.circular(widget.radius),
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: ColoredBox(
          color: AppColors.highlight,
          child: Icon(
            Icons.album_outlined,
            size: widget.size * 0.42,
            color: AppColors.tertiaryText,
          ),
        ),
      ),
    );

    final future = _fileFuture;
    if (future == null) return placeholder;

    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.radius),
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: FutureBuilder<File>(
          future: future,
          builder: (context, snapshot) {
            if (!snapshot.hasData) return placeholder;
            final dpr = MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1.0;
            final pixels = (widget.size * dpr).round().clamp(32, 1024);
            return Image.file(
              snapshot.data!,
              width: widget.size,
              height: widget.size,
              fit: widget.fit,
              cacheWidth: pixels,
              cacheHeight: pixels,
              errorBuilder: (_, __, ___) => placeholder,
            );
          },
        ),
      ),
    );
  }
}

/// Samples a tiny version of the artwork and caches the dominant colour per
/// URL. No extra package is needed and the decode cost stays off the hot path.
class ArtworkPalette {
  ArtworkPalette._();
  static final ArtworkPalette instance = ArtworkPalette._();

  static const int _maxCacheEntries = 64;

  /// Insertion-ordered map used as a small LRU so long search sessions cannot
  /// retain every artwork URL for their whole lifetime.
  final Map<String, Color> _colors = <String, Color>{};
  final Map<String, Future<Color>> _pending = <String, Future<Color>>{};

  Future<Color> colorFor(String? url, {Color fallback = AppColors.highlight}) {
    if (url == null || url.isEmpty) return Future<Color>.value(fallback);
    final cached = _colors[url];
    if (cached != null) {
      _colors.remove(url);
      _colors[url] = cached;
      return Future<Color>.value(cached);
    }
    final pending = _pending[url];
    if (pending != null) return pending;

    final future = _sample(url).then((color) {
      if (_colors.length >= _maxCacheEntries) {
        _colors.remove(_colors.keys.first);
      }
      _colors[url] = color;
      _pending.remove(url);
      return color;
    }).catchError((_) {
      _pending.remove(url);
      return fallback;
    });
    _pending[url] = future;
    return future;
  }

  Future<Color> _sample(String url) async {
    final file = await DefaultCacheManager().getSingleFile(url);
    final bytes = await file.readAsBytes();
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: 48,
      targetHeight: 48,
    );
    ui.Image? image;
    ByteData? data;
    try {
      final frame = await codec.getNextFrame();
      image = frame.image;
      data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    } finally {
      // Sampling must not leave the decoded image or codec alive: long search
      // sessions used to accumulate one full image per artwork URL.
      image?.dispose();
      codec.dispose();
    }
    if (data == null) return AppColors.highlight;

    final buffer = data.buffer.asUint8List();
    final buckets = <int, int>{};
    for (var i = 0; i < buffer.length; i += 16) {
      final r = buffer[i];
      final g = buffer[i + 1];
      final b = buffer[i + 2];
      final max = r > g ? (r > b ? r : b) : (g > b ? g : b);
      final min = r < g ? (r < b ? r : b) : (g < b ? g : b);
      if (max < 40 || max - min < 18) continue;
      final key = (r >> 5) << 6 | (g >> 5) << 3 | (b >> 5);
      buckets[key] = (buckets[key] ?? 0) + 1;
    }

    if (buckets.isEmpty) return AppColors.highlight;
    final best = buckets.entries.reduce(
      (a, b) => a.value >= b.value ? a : b,
    );
    final key = best.key;
    final r = ((key >> 6) & 7) * 36 + 18;
    final g = ((key >> 3) & 7) * 36 + 18;
    final b = (key & 7) * 36 + 18;
    return Color.fromARGB(255, r, g, b);
  }

  /// Blend a sampled artwork colour into the near-black app background.
  Color tint(Color source, [double strength = 0.55]) {
    return Color.lerp(AppColors.background, source, strength) ??
        AppColors.highlight;
  }
}

/// Kept for compatibility with older imports.
typedef TrackArtwork = CachedArtwork;
