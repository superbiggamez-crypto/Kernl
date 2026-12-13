import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kernl/models/track.dart';
import 'package:kernl/services/instance_manager.dart';
import 'package:kernl/services/stream_resolver_service.dart';
import 'package:kernl/services/extractor_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('StreamResolverService', () {
    test('throws when all tiers are exhausted', () async {
      final mgr = MultiTierInstanceManager.instance;
      mgr.resetForTest();

      // Cool down every seeded instance so executeWithFailover has nothing to try.
      for (final base in kSeedInvidiousMirrors) {
        mgr.setCooldownForTest(
          base,
          DateTime.now().add(const Duration(seconds: 30)),
        );
      }
      for (final base in kSeedPipedMirrors) {
        mgr.setCooldownForTest(
          base,
          DateTime.now().add(const Duration(seconds: 30)),
        );
      }
      for (final base in kSeedCobaltMirrors) {
        mgr.setCooldownForTest(
          base,
          DateTime.now().add(const Duration(seconds: 30)),
        );
      }

      final extractor = ExtractorService();
      final resolver = StreamResolverService(mgr, extractor);
      await resolver.init();

      final track = Track(
        id: 'dQw4w9WgXcQ',
        source: 'youtube',
        title: 'Test',
        artist: 'Artist',
        duration: const Duration(seconds: 213),
      );

      expect(
        () => resolver.resolve(track),
        throwsA(isA<StateError>()),
      );

      extractor.dispose();
    });

    test('ResolvedStream.isFresh reflects expiry', () {
      final fresh = ResolvedStream(
        url: 'https://example.com/stream',
        headers: <String, String>{},
        source: 'invidious',
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
      );
      expect(fresh.isFresh, isTrue);

      final stale = ResolvedStream(
        url: 'https://example.com/stream',
        headers: <String, String>{},
        source: 'invidious',
        expiresAt: DateTime.now().subtract(const Duration(seconds: 1)),
      );
      expect(stale.isFresh, isFalse);
    });
  });
}
