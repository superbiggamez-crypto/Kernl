import 'track.dart';

/// Repeat behaviour exposed by the player controls.
enum RepeatMode { off, all, one }

/// Pure queue rules used by [AudioPlayerService].
///
/// The currently playing track is deliberately NOT stored here. This list is
/// strictly the songs that will play after the current one, matching the
/// "Up Next" model used by modern music players.
class PlaybackQueue {
  final List<Track> _tracks = <Track>[];

  List<Track> get items => List.unmodifiable(_tracks);
  int get length => _tracks.length;
  bool get isEmpty => _tracks.isEmpty;
  Track? get next => isEmpty ? null : _tracks.first;

  bool contains(Track track) => _tracks.any(
        (item) => item.id == track.id && item.source == track.source,
      );

  static bool _same(Track a, Track b) => a.id == b.id && a.source == b.source;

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

  /// Insert one track immediately after the current song.
  void addNextUnique(Track track, {Track? excluding}) {
    if (excluding != null && _same(track, excluding)) return;
    if (contains(track)) return;
    _tracks.insert(0, track);
  }

  /// Play [index] and keep only the songs after it.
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

  List<Track> takeFirst(int count) {
    if (count <= 0 || isEmpty) return const <Track>[];
    final taken = _tracks.take(count).toList(growable: false);
    _tracks.removeRange(0, taken.length);
    return taken;
  }

  void remove(Track track) => _tracks.removeWhere((item) => _same(item, track));

  void replaceAt(int index, Track track) {
    if (index < 0 || index >= _tracks.length) return;
    _tracks[index] = track;
  }

  void clear() => _tracks.clear();

  /// Reorder with safe boundaries. [newIndex] is the final requested position.
  void move(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _tracks.length) return;
    var target = newIndex;
    if (target < 0) target = 0;
    if (target >= _tracks.length) target = _tracks.length - 1;
    if (target == oldIndex) return;
    final track = _tracks.removeAt(oldIndex);
    _tracks.insert(target, track);
  }

  /// Shuffle only the upcoming songs. The current song lives outside this
  /// class, so it keeps playing uninterrupted.
  void shuffleUpcoming() {
    if (_tracks.length < 2) return;
    _tracks.shuffle();
  }

  /// Replace the upcoming songs, keeping [current] out of the list.
  void replaceWith(List<Track> tracks, {Track? current}) {
    _tracks
      ..clear()
      ..addAll(
          tracks.where((track) => current == null || !_same(track, current)));
  }
}
