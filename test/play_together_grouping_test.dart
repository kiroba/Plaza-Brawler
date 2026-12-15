// PvP grouping (Kiro, Dec 11, 2026): all PvP lives under PLAY TOGETHER.
// The title screen carries no 2V2 card; PLAY TOGETHER opens a hub with
// 2V2 FIGHT and PVP LOBBY, and 2V2 FIGHT still reaches its mode select —
// no mode lost in the regroup. Solo modes stay on the title screen.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:plaza_brawler/app_state.dart';
import 'package:plaza_brawler/screens/arcade_flow.dart';
import 'package:plaza_brawler/screens/title_screen.dart';

void main() {
  testWidgets('PvP options are grouped under PLAY TOGETHER', (tester) async {
    addTearDown(ArcadeFlow.resetForTest);
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigatorKey, home: const TitleScreen()),
    );
    await tester.pump();

    // Solo modes stay on the title screen; no PvP card beside them.
    for (final label in ['ARCADE', 'QUICK FIGHT', 'SURVIVE', 'ENDLESS']) {
      expect(find.text(label), findsOneWidget, reason: '$label on title');
    }
    expect(find.text('2V2 FIGHT'), findsNothing);
    expect(find.text('PVP LOBBY'), findsNothing);

    await tester.tap(find.text('PLAY TOGETHER'));
    await tester.pump();
    await tester.pump();
    expect(find.text('2V2 FIGHT'), findsOneWidget);
    expect(find.text('PVP LOBBY'), findsOneWidget);

    // 2V2 is still reachable: it opens the team mode select.
    await tester.tap(find.text('2V2 FIGHT'));
    await tester.pump();
    await tester.pump();
    expect(find.text('FIND 2v2 MATCH'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
