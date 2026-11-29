import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kernl/services/dj/dj_config.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('intro and low-power preferences persist', () async {
    final config = DjConfig();
    await config.load();
    expect(config.introShown, isFalse);
    expect(config.respectLowPower, isTrue);

    await config.update(() {
      config.introShown = true;
      config.respectLowPower = false;
    });

    final reloaded = DjConfig();
    await reloaded.load();
    expect(reloaded.introShown, isTrue);
    expect(reloaded.respectLowPower, isFalse);
  });
}
