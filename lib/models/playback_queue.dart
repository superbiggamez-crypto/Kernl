import 'track.dart';

/// Pure queue rules used by [AudioPlayerService].
///
/// The currently playing track is deliberately NOT stored here. This list is
/// strictly the songs that will play after the current one, matching how
/// Spotify/Apple Music show an "Up Next" queue.
class PlaybackQueue {
  final List<Track> _tracks = <Track>[];

  List<Track> get items => List.unmodifiable(_tracks);
  int get length => _tracks.length;
  bool get isEmpty => _tracks.isEmpty;
  Track? get next => isEmpty ? null : _tracks.first;

  bool contains(Track track) => _tracks.any(
        (item) => item.id == track.id && item.source == track.source,
      );

  static bool _same(Track a, Track b) =>
      a.id == b.id && a.source == b.source;

  /// Replace the queue with [tracks] after [now] starts playing.
  void playNow(Track now, List<Track> tracks) {
    _tracks
      ..clear()
      ..addAll(tracks.where((track) => !_same(track, now)));
  }

  /// Append tracks once, ignoring duplicates and [excluding].
  void addAllUnique(List<Track> tracks, {Track? excluding}) {
    for (final track in tracks) {
      if (excluding != null && _same(track, excluding)) continue;
      if (contains(track)) continue;
      _tracks.add(track);
    }
  }

  void addUnique(Track track, {Track? excluding}) =>
      addAllUnique([track], excluding: excluding);

  /// Play [index] and keep only the songs after it.
  ///
  /// This is the normal "play from here" behavior: earlier queued songs are
  /// dropped instead of mysteriously reappearing after the selected song.
  Track? playFromHere(int index) {
    if (index < 0 || index >= _tracks.length) return null;
    final selected = _tracks[index];
    final rest = _tracks.skip(index + 1).toList(growable: false);
    _tracks
      ..clear()
      ..addAll(rest);
    return selected;
  }

  Track? takeNext() => isEmpty ? null : _tracks.removeAt(0);

  void remove(Track track) =>
      _tracks.removeWhere((item) => _same(item, track));

  void clear() => _tracks.clear();

  void move(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _tracks.length) return;
    var target = newIndex;
    if (target < 0) target = 0;
    if (target >= _tracks.length) target = _tracks.length - 1;
    if (target == oldIndex) return;
    final track = _tracks.removeAt(oldIndex);
    _tracks.insert(target, track);
  }
}
