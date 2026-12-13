import 'package:flutter_test/flutter_test.dart';
import 'package:kernl/services/features/state_restoration_service.dart';

void main() {
  group('KernlRestorationState serialization', () {
    test('round trips tab, route and position', () {
      final savedAt = DateTime.utc(2026, 11, 29, 12, 30);
      final state = KernlRestorationState(
        tab: 2,
        route: '/queue',
        position: const Duration(seconds: 93, milliseconds: 250),
        savedAt: savedAt,
      );

      final json = state.toJson();
      expect(json['tab'], 2);
      expect(json['route'], '/queue');
      expect(json['positionMs'], 93250);
      expect(json['savedAt'], savedAt.toIso8601String());

      expect(KernlRestorationState.fromJson(json), state);
    });

    test('defaults missing and malformed fields safely', () {
      final state = KernlRestorationState.fromJson(<String, dynamic>{
        'tab': -4,
        'positionMs': -100,
        'savedAt': 'not-a-date',
      });
      expect(state.tab, 0);
      expect(state.route, '');
      expect(state.position, Duration.zero);
      expect(state.savedAt, isNull);
    });

    test('accepts num values from JSON decoding', () {
      final state = KernlRestorationState.fromJson(<String, dynamic>{
        'tab': 1.0,
        'positionMs': 1500.5,
      });
      expect(state.tab, 1);
      expect(state.position, const Duration(milliseconds: 1500));
    });

    test('copyWith can clear savedAt', () {
      final original = KernlRestorationState(
        tab: 1,
        savedAt: DateTime.utc(2026),
      );
      final updated = original.copyWith(clearSavedAt: true);
      expect(updated.savedAt, isNull);
      expect(updated.tab, 1);
      expect(original.savedAt, isNotNull);
    });

    test('pure deserializer matches factory', () {
      final service = StateRestorationService();
      final json = <String, dynamic>{
        'tab': 0,
        'route': '/player',
        'positionMs': 42,
      };
      expect(
        service.deserialize(json),
        KernlRestorationState.fromJson(json),
      );
    });
  });
}
