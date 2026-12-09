// Pause menu (Dec 5, 2026 fix): the fight screen's pause button opens a real
// menu — Resume, Settings, Move List, Quit — in non-PvP modes. PvP shows no
// pause button and no menu (Nov 26 ruling). The kiosk auto-pause keeps the
// plain tap-to-resume overlay, never the menu.
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:plaza_brawler/net/pvp_lockstep.dart';
import 'package:plaza_brawler/net/pvp_session.dart';
import 'package:plaza_brawler/npc/zodiac_offline.dart';
import 'package:plaza_brawler/screens/fighter_screen.dart';
import 'package:plaza_brawler/screens/settings_screen.dart';

Future<void> _pumpQuickFight(
  WidgetTester tester, {
  PvpLockstep? lockstep,
}) async {
  tester.view.physicalSize = const Size(360, 640);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final roster = offlineRoster();
  await tester.pumpWidget(
    MaterialApp(
      home: FighterScreen(
        config: FightConfig(
          p1: roster[0],
          p2: roster[1],
          seed: 1,
          mode: 'quick',
          lockstep: lockstep,
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Pause'));
  await tester.pump();
  expect(find.text('PAUSED'), findsOneWidget);
  for (final label in ['RESUME', 'SETTINGS', 'MOVE LIST', 'QUIT']) {
    expect(find.text(label), findsOneWidget, reason: label);
  }
}

void main() {
  testWidgets('pause button opens the menu; Resume closes it', (
    WidgetTester tester,
  ) async {
    await _pumpQuickFight(tester);
    expect(find.text('PAUSED'), findsNothing);
    await _openMenu(tester);
    await tester.tap(find.text('RESUME'));
    await tester.pump();
    expect(find.text('PAUSED'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Move List opens the how-to-play card', (
    WidgetTester tester,
  ) async {
    await _pumpQuickFight(tester);
    await _openMenu(tester);
    await tester.tap(find.text('MOVE LIST'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('HOW TO PLAY'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Settings opens the real settings screen', (
    WidgetTester tester,
  ) async {
    await _pumpQuickFight(tester);
    await _openMenu(tester);
    await tester.tap(find.text('SETTINGS'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Quit pops the fight screen', (WidgetTester tester) async {
    // The fight is never the root route in the app (the title / flow
    // backdrop sits under it), so push it onto a stack first: popping the
    // root route is a no-op and would prove nothing.
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final roster = offlineRoster();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => FighterScreen(
                      config: FightConfig(
                        p1: roster[0],
                        p2: roster[1],
                        seed: 1,
                        mode: 'quick',
                      ),
                    ),
                  ),
                ),
                child: const Text('GO'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('GO'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(FighterScreen), findsOneWidget);
    await _openMenu(tester);
    await tester.tap(find.text('QUIT'));
    await tester.pump();
    // Let the 300 ms pop transition finish: the route stays in the tree
    // until the animation ends.
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(FighterScreen), findsNothing);
    expect(find.text('GO'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PvP shows no pause button', (WidgetTester tester) async {
    final lockstep = PvpLockstep(
      isHost: true,
      sessionId: 'test',
      messages: const Stream<PvpMessage>.empty(),
      send: (_) {},
      done: Completer<void>().future,
    );
    addTearDown(lockstep.dispose);
    await _pumpQuickFight(tester, lockstep: lockstep);
    expect(find.byTooltip('Pause'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
