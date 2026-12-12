// Entrypoint slice tests (Dec 6, 2026): the title screen's ENDLESS card
// reaches a fight screen actually running mode 'endless' — 1P and 2P.
// The path is title -> ENDLESS card -> 1P/2P select -> character select
// -> (how to play, first time) -> VS splash -> fight. The HUD's
// 'ENDLESS  WAVE 1' line only renders when the fight config carries an
// EndlessRun, so finding it proves the fight screen runs in endless mode
// rather than merely existing somewhere in the tree.
//
// Test note: the flow persists the picked fighter through secure storage,
// whose platform channel never answers in flutter_test — the mock below
// answers it, or setChosenSign would park the flow forever. The flow
// guard is released in tearDown: each test abandons its flow at the
// fight screen, and without the reset the next tap would be ignored.
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:plaza_brawler/app_state.dart';
import 'package:plaza_brawler/screens/arcade_flow.dart';
import 'package:plaza_brawler/screens/fighter_screen.dart';
import 'package:plaza_brawler/screens/title_screen.dart';

/// Answers the flutter_secure_storage channel (read/write/delete all
/// return null) so app-state persistence completes in tests.
void _mockSecureStorage() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (MethodCall call) async => null,
      );
}

Future<void> _pumpTitle(WidgetTester tester) async {
  _mockSecureStorage();
  addTearDown(ArcadeFlow.resetForTest);
  tester.view.physicalSize = const Size(800, 360);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(navigatorKey: navigatorKey, home: const TitleScreen()),
  );
  await tester.pump();
}

/// Drives from the title screen to the endless fight screen, choosing
/// [players] (1 or 2) at the select dialog. Returns once the fight screen
/// is up.
Future<void> _toEndlessFight(WidgetTester tester, int players) async {
  await _pumpTitle(tester);
  expect(find.text('ENDLESS'), findsOneWidget);
  await tester.tap(find.text('ENDLESS'));
  await tester.pump();
  await tester.pump();
  expect(find.text('ENDLESS — HOW MANY PLAYERS?'), findsOneWidget);
  await tester.tap(find.text(players == 1 ? '1 PLAYER' : '2 PLAYERS'));
  await tester.pump();
  await tester.pump();
  // Character select: pick the current fighter (Aries first).
  final choose = find.byWidgetPredicate(
    (w) =>
        w is Text &&
        w.data != null &&
        w.data!.startsWith('CHOOSE ') &&
        w.data != 'CHOOSE YOUR FIGHTER',
  );
  expect(choose, findsOneWidget);
  await tester.tap(choose);
  await tester.pump();
  await tester.pump();
  // How to play shows the first time only. The card scrolls on a short
  // landscape screen, so the button starts below the fold.
  final gotIt = find.text('GOT IT');
  if (gotIt.evaluate().isNotEmpty) {
    await tester.ensureVisible(gotIt);
    await tester.pumpAndSettle();
    await tester.tap(gotIt);
    await tester.pump();
    await tester.pump();
  }
  // VS splash: auto-advances after 2 s.
  await tester.pump(const Duration(seconds: 3));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  expect(find.byType(FighterScreen), findsOneWidget);
}

void main() {
  testWidgets('ENDLESS card -> 1P select -> fight runs endless mode', (
    WidgetTester tester,
  ) async {
    await _toEndlessFight(tester, 1);
    expect(find.textContaining('ENDLESS  WAVE 1'), findsOneWidget);
    // No round timer in endless mode.
    expect(find.text('\u221e'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ENDLESS card -> 2P select -> co-op fight, partner unlinked', (
    WidgetTester tester,
  ) async {
    await _toEndlessFight(tester, 2);
    expect(find.textContaining('ENDLESS  WAVE 1'), findsOneWidget);
    // The partner link is the next slice: the HUD says so plainly.
    expect(find.textContaining('PARTNER NOT LINKED'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
