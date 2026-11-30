import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kernl/models/track.dart';
import 'package:kernl/ui/app_theme.dart';
import 'package:kernl/ui/widgets/track_tile.dart';

const _track = Track(
  id: 'track-1',
  source: 'youtube',
  title: 'Test track',
  artist: 'Test artist',
  duration: Duration(minutes: 3),
);

void main() {
  testWidgets('track menu only shows actions that have handlers',
      (tester) async {
    var playedNext = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: TrackTile(
            track: _track,
            onPlayNext: () => playedNext = true,
          ),
        ),
      ),
    );

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();

    expect(find.text('Play next'), findsOneWidget);
    expect(find.text('Add to queue'), findsNothing);
    expect(find.text('Play now'), findsNothing);
    expect(find.text('Go to artist'), findsNothing);
    expect(find.text('Watch video'), findsNothing);

    await tester.tap(find.text('Play next'));
    await tester.pumpAndSettle();
    expect(playedNext, isTrue);
  });

  testWidgets('track without actions has no inert overflow button',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: const Scaffold(body: TrackTile(track: _track)),
      ),
    );

    expect(find.byIcon(Icons.more_vert), findsNothing);
    expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNull);
  });
}
