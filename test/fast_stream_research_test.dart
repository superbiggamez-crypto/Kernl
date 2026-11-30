import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kernl/models/track.dart';
import 'package:kernl/services/instance_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('Track.fromInvidiousJson', () {
    test('parses title, artist, duration, and id from search JSON', () {
      final track = Track.fromInvidiousJson(<String, dynamic>{
        'videoId': 'dQw4w9WgXcQ',
        'title': 'Test Song',
        'authorName': 'Test Artist',
        'lengthSeconds': 213,
      });

      expect(track.id, 'dQw4w9WgXcQ');
      expect(track.source, 'youtube');
      expect(track.title, 'Test Song');
      expect(track.artist, 'Test Artist');
      expect(track.duration, const Duration(seconds: 213));
    });

    test('author falls back to author when authorName missing', () {
      final track = Track.fromInvidiousJson(<String, dynamic>{
        'videoId': 'abc',
        'title': 'Song',
        'author': 'Fallback Artist',
        'lengthSeconds': 100,
      });
      expect(track.artist, 'Fallback Artist');
    });

    test('selects highest-quality thumbnail from videoThumbnails', () {
      final track = Track.fromInvidiousJson(<String, dynamic>{
        'videoId': 'vid1',
        'title': 'Song',
        'authorName': 'Artist',
        'lengthSeconds': 100,
        'videoThumbnails': <Map<String, dynamic>>[
          {'url': 'https://i.ytimg.com/vi/vid1/default.jpg', 'quality': 'default', 'width': 120, 'height': 90},
          {'url': 'https://i.ytimg.com/vi/vid1/maxres.jpg', 'quality': 'maxres', 'width': 1920, 'height': 1080},
          {'url': 'https://i.ytimg.com/vi/vid1/hq.jpg', 'quality': 'high', 'width': 480, 'height': 360},
        ],
      });
      expect(track.artworkUrl, 'https://i.ytimg.com/vi/vid1/maxres.jpg');
    });

    test('falls back to standard YouTube thumbnail when none provided', () {
      final track = Track.fromInvidiousJson(<String, dynamic>{
        'videoId': 'vid2',
        'title': 'Song',
        'authorName': 'Artist',
        'lengthSeconds': 100,
      });
      expect(track.artworkUrl, 'https://i.ytimg.com/vi/vid2/hqdefault.jpg');
    });
  });

  group('MultiTierInstanceManager failover rotation', () {
    test('seeds are tried first and ranked list is available', () {
      final mgr = MultiTierInstanceManager.instance;
      mgr.resetForTest();
      mgr.init();

      final available = mgr.availableInvidious;
      expect(available, isNotEmpty);
      // Seeds lead the list.
      expect(available.first, kSeedInvidiousMirrors.first);
    });

    test('reportFailure demotes a mirror to the end', () {
      final mgr = MultiTierInstanceManager.instance;
      mgr.resetForTest();

      final base = 'https://inv.test';
      mgr.setRankedForTest(InstanceTier.invidious, <String>[base, 'https://seed.test']);

      mgr.reportFailure(base);

      // Demoted to the end of the ranked list (and cooled down, so excluded
      // from availableInvidious).
      expect(mgr.rankedInvidious.last, base);
    });

    test('cooled-down mirror is excluded from availableInvidious', () {
      final mgr = MultiTierInstanceManager.instance;
      mgr.resetForTest();

      final base = 'https://inv.cool';
      mgr.setRankedForTest(InstanceTier.invidious, <String>[base, 'https://seed.test']);
      mgr.setCooldownForTest(base, DateTime.now().add(const Duration(seconds: 30)));

      expect(mgr.availableInvidious, isNot(contains(base)));
    });

    test('cooldown expiry restores mirror to available', () {
      final mgr = MultiTierInstanceManager.instance;
      mgr.resetForTest();

      final base = 'https://inv.expired';
      mgr.setRankedForTest(InstanceTier.invidious, <String>[base, 'https://seed.test']);
      mgr.setCooldownForTest(base, DateTime.now().subtract(const Duration(seconds: 1)));

      expect(mgr.availableInvidious, contains(base));
    });
  });
}
