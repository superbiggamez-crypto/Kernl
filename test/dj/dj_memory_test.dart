import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kernl/services/dj/dj_memory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('long-term notes survive a new day and delete individually', () async {
    final memory = DjMemory();
    await memory.load();
    memory.addNote('More Punjabi hip-hop');
    memory.addNote('No slow songs before noon');
    await memory.save();

    final reloaded = DjMemory();
    await reloaded.load();
    expect(reloaded.notes, contains('More Punjabi hip-hop'));
    expect(reloaded.notes, contains('No slow songs before noon'));

    reloaded.removeNote('No slow songs before noon');
    await reloaded.save();
    final afterDelete = DjMemory();
    await afterDelete.load();
    expect(afterDelete.notes, ['More Punjabi hip-hop']);
  });

  test('clearAll removes chat, preferences, and notes', () async {
    final memory = DjMemory();
    await memory.load();
    memory.addUserMessage('play something chill');
    memory.addAssistantMessage('On it.');
    memory.setPreference('no_artist', 'drake');
    memory.addNote('Remember this');
    memory.clearAll();

    expect(memory.messages, isEmpty);
    expect(memory.sessionPreferences, isEmpty);
    expect(memory.notes, isEmpty);
  });
}
