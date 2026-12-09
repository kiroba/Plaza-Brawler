// Widget tests for the in-fight touch pad layout (Nov 28, 2026 — Kiro's
// post-playtest button fix): Block and Throw sit over the directional stick on
// the left; HP HK / LP LK do not move; SPECIAL sits over the attacks on the
// right and shows only on a full meter; pressing SPECIAL sends the special bit.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:plaza_brawler/game/input.dart';
import 'package:plaza_brawler/game/match_engine.dart';
import 'package:plaza_brawler/npc/zodiac_offline.dart';
import 'package:plaza_brawler/screens/fighter_screen.dart';

MatchSnapshot _snap() => MatchEngine(
  p1: offlineFighter('aries')!,
  p2: offlineFighter('scorpio')!,
).snapshot;

Future<void> _pump(
  WidgetTester tester,
  TouchInput input, {
  required bool ready,
  bool compact = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          children: [
            Positioned(
              left: 8,
              right: 8,
              bottom: 8,
              child: FightTouchPad(
                input: input,
                compact: compact,
                specialReady: ready,
              ),
            ),
          ],
        ),
      ),
    ),
  );
  // The SPECIAL effects loop forever, so step time instead of settling.
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  testWidgets('SPECIAL is hidden until the meter is full', (tester) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final input = TouchInput();

    await _pump(tester, input, ready: false);
    expect(find.text('SPECIAL'), findsNothing);
    expect(find.text('S'), findsNothing);
    for (final l in ['HP', 'HK', 'LP', 'LK', 'B', 'T']) {
      expect(find.text(l), findsOneWidget, reason: l);
    }

    await _pump(tester, input, ready: true);
    expect(find.text('SPECIAL'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('basic attacks stay put whether or not SPECIAL shows', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final input = TouchInput();
    const keys = ['pad-hp', 'pad-hk', 'pad-lp', 'pad-lk'];

    await _pump(tester, input, ready: false);
    final before = {
      for (final k in keys) k: tester.getRect(find.byKey(ValueKey(k))),
    };
    await _pump(tester, input, ready: true);
    for (final k in keys) {
      expect(tester.getRect(find.byKey(ValueKey(k))), before[k], reason: k);
    }
    // HP HK on top of LP LK, all on the right half.
    expect(before['pad-hp']!.bottom, lessThan(before['pad-lp']!.top));
    expect(before['pad-hp']!.left, greaterThan(400));
  });

  testWidgets('Block and Throw sit over the stick; SPECIAL over the attacks', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final input = TouchInput();
    await _pump(tester, input, ready: true);

    final block = tester.getRect(find.byKey(const ValueKey('pad-block')));
    final throwPad = tester.getRect(find.byKey(const ValueKey('pad-throw')));
    final hp = tester.getRect(find.byKey(const ValueKey('pad-hp')));
    final hk = tester.getRect(find.byKey(const ValueKey('pad-hk')));
    final special = tester.getRect(find.byKey(const ValueKey('pad-special')));

    // Left side, side by side, above the attacks' row line.
    expect(block.right, lessThan(400));
    expect(throwPad.right, lessThan(400));
    expect(block.right, lessThanOrEqualTo(throwPad.left));
    // SPECIAL is above HP/HK and spans them.
    expect(special.bottom, lessThanOrEqualTo(hp.top));
    expect(special.left, closeTo(hp.left, 4));
    expect(special.right, closeTo(hk.right, 4));
    expect(special.height, greaterThanOrEqualTo(56 * 0.9));
  });

  testWidgets('fits a short landscape phone (compact) with SPECIAL showing', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(740, 340);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await _pump(tester, TouchInput(), ready: true, compact: true);
    expect(tester.takeException(), isNull);
    final special = tester.getRect(find.byKey(const ValueKey('pad-special')));
    expect(special.top, greaterThanOrEqualTo(0));
  });

  testWidgets('pressing SPECIAL sends the special bit', (tester) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final input = TouchInput();
    await _pump(tester, input, ready: true);

    final g = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('pad-special'))),
    );
    await tester.pump();
    expect(input.poll(_snap()).bits & FighterIntent.special, isNot(0));
    await g.up();
    await tester.pump();
    expect(input.poll(_snap()).bits & FighterIntent.special, 0);
  });

  testWidgets('SPECIAL vanishing while held releases the bit', (tester) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final input = TouchInput();
    await _pump(tester, input, ready: true);
    final g = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('pad-special'))),
    );
    await tester.pump();
    input.poll(_snap()); // clear the latch
    await _pump(tester, input, ready: false); // meter spent
    expect(input.poll(_snap()).bits & FighterIntent.special, 0);
    await g.up();
  });
}
