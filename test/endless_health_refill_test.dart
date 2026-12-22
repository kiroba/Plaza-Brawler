// Endless health refill (Kiro, Dec 22, 2026): HP carries across waves
// plus a +25% max-HP refill at wave clear, with a visible "+N HP" pop.
// Endless only — other modes start full, as before.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:brawler_core/game/endless.dart';
import 'package:brawler_core/game/match_engine.dart';
import 'package:brawler_core/npc/zodiac_offline.dart';
import 'package:plaza_brawler/screens/fighter_screen.dart';

Future<MatchEngine> _pumpFight(
  WidgetTester tester, {
  required String mode,
  EndlessRun? endless,
}) async {
  tester.view.physicalSize = const Size(844, 390);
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
          mode: mode,
          endless: endless,
        ),
      ),
    ),
  );
  await tester.pump();
  final state = tester.state(find.byType(FighterScreen)) as dynamic;
  return state.engineForTest as MatchEngine;
}

void main() {
  testWidgets('endless wave 2 starts at carried HP and shows +HP pop', (
    tester,
  ) async {
    final roster = offlineRoster();
    final run = EndlessRun(seed: 7, player: roster[0]);
    run.onWaveCleared(remainingHp: 10);
    final carried = run.playerHp!;
    expect(carried, greaterThan(10));
    final engine = await _pumpFight(tester, mode: 'endless', endless: run);
    expect(engine.p1.hp, carried);
    expect(find.text('+${run.lastRefillAmount} HP'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('non-endless modes ignore carried HP and start full', (
    tester,
  ) async {
    final roster = offlineRoster();
    final run = EndlessRun(seed: 7, player: roster[0]);
    run.onWaveCleared(remainingHp: 10);
    final engine = await _pumpFight(tester, mode: 'quick', endless: run);
    expect(engine.p1.hp, engine.p1.maxHp);
    expect(find.text('+${run.lastRefillAmount} HP'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
