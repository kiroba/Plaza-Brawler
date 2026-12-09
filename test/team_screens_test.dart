// Widget smoke tests for the 2v2 screens (spec v0.2 §5, §9): mode select
// with the 2v1 Finish toggle (OFF by default), team confirm with the
// setting badge, and the team result screen.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:plaza_brawler/game/cpu_brain.dart';
import 'package:plaza_brawler/game/fighter.dart';
import 'package:plaza_brawler/game/input.dart';
import 'package:plaza_brawler/game/team_match.dart';
import 'package:plaza_brawler/npc/zodiac_offline.dart';
import 'package:plaza_brawler/screens/fighter_screen.dart';
import 'package:plaza_brawler/screens/team_fight_screen.dart';
import 'package:plaza_brawler/screens/team_setup_screen.dart';

FighterDef _f(String sign) => offlineFighter(sign)!;

TeamMatch _match() {
  final m = TeamMatch(
    TeamMatchConfig(
      slots: [
        TeamSlot(index: 0, name: 'You', def: _f('aries'), isLocal: true),
        TeamSlot(index: 1, name: 'Partner', def: _f('taurus'), isBot: true),
        TeamSlot(index: 2, name: 'Rival A', def: _f('gemini'), isBot: true),
        TeamSlot(index: 3, name: 'Rival B', def: _f('cancer'), isBot: true),
      ],
      twoVOneFinish: true,
      seed: 7,
    ),
  );
  // Duel A decided for slot 0 so the result screen has something to show.
  m.duelA.p2.hp = 0;
  return m;
}

void main() {
  testWidgets('mode select shows 1v1/2v2 and the 2v1 toggle OFF by default', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(home: TeamModeSelectScreen(lastMode: '1v1')),
    );
    await tester.pump();
    expect(find.text('1v1'), findsOneWidget);
    expect(find.text('2v2'), findsOneWidget);
    // 2v2 picked: the toggle appears, OFF by default.
    await tester.tap(find.text('2v2'));
    await tester.pump();
    expect(find.text('2v1 Finish'), findsOneWidget);
    final toggle = tester.widget<SwitchListTile>(
      find.byType(SwitchListTile),
    );
    expect(toggle.value, isFalse);
    expect(find.text('HOST A 2v2 MATCH BY QR INSTEAD'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('2v1 Finish toggle flips ON', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(home: TeamModeSelectScreen(lastMode: '2v2')),
    );
    await tester.pump();
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
    );
    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('team confirm shows the badge and all four fighters', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final m = _match();
    await tester.pumpWidget(
      MaterialApp(
        home: TeamConfirmScreen(
          slots: m.config.slots,
          twoVOneFinish: true,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('2v1 Finish: ON'), findsOneWidget);
    expect(find.text('YOUR TEAM'), findsOneWidget);
    expect(find.text('RIVALS'), findsOneWidget);
    expect(find.text('You'), findsOneWidget);
    expect(find.text('Partner'), findsOneWidget);
    expect(find.textContaining('BOT'), findsNWidgets(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('team result shows both duels and the next steps', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final m = _match();
    await tester.pumpWidget(
      MaterialApp(home: TeamResultScreen(match: m)),
    );
    await tester.pump();
    expect(find.textContaining('Duel A:'), findsOneWidget);
    expect(find.textContaining('Duel B:'), findsOneWidget);
    expect(find.text('REMATCH'), findsOneWidget);
    expect(find.text('QUICK FIGHT AGAIN'), findsOneWidget);
    expect(find.text('LEAVE'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fight screen renders both rings and the fixed touch pad', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final m = _match();
    // All four slots bot-driven for the smoke test (the local slot's
    // touch pad still renders, driven by nothing).
    final touch = TouchInput();
    final keys = KeyboardInput();
    for (var i = 0; i < 4; i++) {
      m.bindInput(
        i,
        CpuInput(
          CpuBrain(def: m.slot(i).def, difficulty: 0.5, seed: i),
          side: m.slot(i).duelSide,
        ),
      );
    }
    m.bindInput(0, MergedInput([touch, keys]));
    await tester.pumpWidget(
      MaterialApp(
        home: TeamFightScreen(
          config: TeamFightConfig(
            match: m,
            localSlot: 0,
            touch: touch,
            keys: keys,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('YOUR TEAM'), findsOneWidget);
    expect(find.text('RIVALS'), findsOneWidget);
    // The partner status strip is showing.
    expect(find.textContaining('Partner'), findsOneWidget);
    // The fixed touch pad is present and unchanged.
    expect(find.byType(FightTouchPad), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
