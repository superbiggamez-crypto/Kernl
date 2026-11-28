import 'package:flutter_test/flutter_test.dart';
import 'package:kernl/models/playback_queue.dart';
import 'package:kernl/models/track.dart';

Track _track(String id, {String source = 'soundcloud'}) => Track(
      id: id,
      source: source,
      title: 'Song $id',
      artist: 'Artist $id',
      streamUrl: '',
      duration: const Duration(minutes: 3),
    );

void main() {
  group('PlaybackQueue', () {
    test('playNow starts tapped song and keeps the rest of the context', () {
      final queue = PlaybackQueue();
      final a = _track('a');
      final b = _track('b');
      final c = _track('c');

      queue.playNow(b, [a, b, c]);

      expect(queue.items, [a, c]);
      expect(queue.next, a);
    });

    test('enqueue appends once and never duplicates', () {
      final queue = PlaybackQueue();
      final a = _track('a');

      queue.addUnique(a);
      queue.addUnique(a);
      queue.addUnique(_track('a', source: 'youtube'));

      expect(queue.length, 2);
    });

    test('playFromHere drops earlier items', () {
      final queue = PlaybackQueue();
      final a = _track('a');
      final b = _track('b');
      final c = _track('c');
      queue.addAllUnique([a, b, c]);

      final selected = queue.playFromHere(1);

      expect(selected, b);
      expect(queue.items, [c]);
    });

    test('takeNext returns songs in order', () {
      final queue = PlaybackQueue();
      final a = _track('a');
      final b = _track('b');
      queue.addAllUnique([a, b]);

      expect(queue.takeNext(), a);
      expect(queue.takeNext(), b);
      expect(queue.takeNext(), isNull);
    });

    test('move reorders without losing tracks', () {
      final queue = PlaybackQueue();
      final a = _track('a');
      final b = _track('b');
      final c = _track('c');
      queue.addAllUnique([a, b, c]);

      queue.move(0, 2);

      expect(queue.items, [b, c, a]);
    });

    test('removing the current preloaded track retains later songs', () {
      final queue = PlaybackQueue();
      final b = _track('b');
      final c = _track('c');
      final d = _track('d');
      queue.addAllUnique([b, c, d]);

      // A preloaded track becoming current should consume only itself.
      queue.remove(c);

      expect(queue.items, [b, d]);
    });

    test('add next inserts directly after the current song', () {
      final queue = PlaybackQueue();
      final a = _track('a');
      final b = _track('b');
      final c = _track('c');
      queue.addAllUnique([a, b]);

      queue.addNextUnique(c);

      expect(queue.items, [c, a, b]);
    });
  });
}
