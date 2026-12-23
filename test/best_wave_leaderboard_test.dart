// Best-wave persistence + Endless leaderboard + projectile surfacing
// (Dec 18, 2026 slice): the best Endless wave survives a fresh AppState
// load and only ever raises; Endless entries rank on their own High
// Scores board, never against Arcade score; the Endless end screen and
// the move list say what Kiro needs to see; and the projectile combo
// fires through the real title -> fight -> keyboard input path.
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'package:plaza_brawler/app_state.dart';
import 'package:brawler_core/game/combo_special.dart';
import 'package:brawler_core/game/endless.dart';
import 'package:brawler_core/game/match_engine.dart';
import 'package:brawler_core/game/records.dart';
import 'package:brawler_core/npc/zodiac_offline.dart';
import 'package:plaza_brawler/game/high_scores.dart';
import 'package:plaza_brawler/screens/arcade_flow.dart';
import 'package:plaza_brawler/screens/endless_end_screen.dart';
import 'package:plaza_brawler/screens/fighter_screen.dart';
import 'package:plaza_brawler/screens/how_to_play_screen.dart';
import 'package:plaza_brawler/screens/title_screen.dart';

const _kEndlessBestWave = 'plaza_brawler_endless_best_wave_v1';

Future<Object?> _storageHandler(
  Map<String, String> store,
  MethodCall call,
) async {
  final args = call.arguments is Map ? call.arguments as Map : const {};
  final key = args['key'] as String?;
  switch (call.method) {
    case 'read':
      return store[key];
    case 'containsKey':
      return store.containsKey(key);
    case 'write':
      if (key != null) store[key] = (args['value'] as String?) ?? '';
      return null;
    case 'delete':
      store.remove(key);
      return null;
    case 'deleteAll':
      store.clear();
      return null;
    case 'readAll':
      return Map<String, String>.from(store);
    default:
      return null;
  }
}

/// In-memory stand-in for the sqflite Database, honoring just the
/// insert/query/delete shapes HighScoreRepo uses, mode filter included.
class _FakeDb implements Database {
  final List<Map<String, Object?>> rows = [];
  int _nextId = 1;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final name = invocation.memberName;
    if (name == #insert) {
      final values = Map<String, Object?>.from(
        invocation.positionalArguments[1] as Map,
      );
      values['id'] = _nextId++;
      rows.add(values);
      return Future<int>.value(values['id'] as int);
    }
    if (name == #query) {
      final where = invocation.namedArguments[#where] as String?;
      final args = (invocation.namedArguments[#whereArgs] as List?) ?? const [];
      var out = rows.where((r) {
        if (where == null) return true;
        if (where.contains('mode = ?')) return r['mode'] == args.first;
        return true;
      }).toList();
      out.sort((a, b) {
        final c = (b['score'] as int).compareTo(a['score'] as int);
        return c != 0 ? c : (a['ts'] as int).compareTo(b['ts'] as int);
      });
      final limit = invocation.namedArguments[#limit] as int?;
      if (limit != null && out.length > limit) out = out.sublist(0, limit);
      return Future<List<Map<String, Object?>>>.value(out);
    }
    if (name == #delete) {
      final where = invocation.namedArguments[#where] as String?;
      final args = (invocation.namedArguments[#whereArgs] as List?) ?? const [];
      if (where == null) {
        final n = rows.length;
        rows.clear();
        return Future<int>.value(n);
      }
      // 'mode = ? AND id NOT IN (?,...)'
      final mode = args.first;
      final keepIds = args.skip(1).toSet();
      final before = rows.length;
      rows.removeWhere((r) => r['mode'] == mode && !keepIds.contains(r['id']));
      return Future<int>.value(before - rows.length);
    }
    return super.noSuchMethod(invocation);
  }
}

void main() {
  group('best wave persistence', () {
    late Map<String, String> store;

    setUp(() {
      store = {};
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel(
          'plugins.it_nomads.com/flutter_secure_storage',
        ),
        (call) => _storageHandler(store, call),
      );
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel(
          'plugins.it_nomads.com/flutter_secure_storage',
        ),
        null,
      );
    });

    test(
      'best wave survives a fresh load; shorter runs never lower it',
      () async {
        final first = AppState();
        await first.load();
        expect(first.endlessBestWave, 0);

        expect(await first.recordEndlessBestWave(4), isTrue);
        expect(first.endlessBestWave, 4);
        expect(store[_kEndlessBestWave], '4');

        expect(await first.recordEndlessBestWave(2), isFalse);
        expect(first.endlessBestWave, 4);
        expect(store[_kEndlessBestWave], '4');

        final second = AppState();
        await second.load();
        expect(second.endlessBestWave, 4);
      },
    );
  });

  group('endless leaderboard board', () {
    test('endless entries rank apart from arcade scores', () async {
      final db = _FakeDb();
      final repo = HighScoreRepo(open: () async => db);

      // A big Arcade score must not crowd out a small wave count.
      await repo.add(
        const HighScoreEntry(
          initials: 'ARC',
          score: 9000,
          sign: 'aries',
          reached: 12,
          ts: 1,
        ),
      );
      expect(await repo.qualifies(3, mode: 'endless'), isTrue);
      final rank = await repo.add(
        const HighScoreEntry(
          initials: 'END',
          score: 3,
          sign: 'leo',
          reached: 4,
          ts: 2,
          mode: 'endless',
        ),
      );
      expect(rank, 1);

      final arcade = await repo.top();
      expect(arcade.map((e) => e.initials), ['ARC']);
      final endless = await repo.top(mode: 'endless');
      expect(endless.map((e) => e.initials), ['END']);
      expect(endless.single.mode, 'endless');
      expect(endless.single.score, 3);
    });

    test('entry mode round-trips; old rows read as arcade', () {
      const e = HighScoreEntry(
        initials: 'END',
        score: 5,
        sign: 'leo',
        reached: 6,
        ts: 3,
        mode: 'endless',
      );
      expect(HighScoreEntry.fromRow(e.toRow()).mode, 'endless');
      final old = e.toRow()..remove('mode');
      expect(HighScoreEntry.fromRow(old).mode, 'arcade');
    });
  });

  group('surfaces', () {
    testWidgets('endless end screen shows best wave and NEW BEST', (
      tester,
    ) async {
      final run = EndlessRun(seed: 7, player: offlineFighter('aries')!);
      run.wavesCleared = 3;
      await tester.pumpWidget(
        MaterialApp(
          home: EndlessEndScreen(run: run, bestWave: 3, isNewBest: true),
        ),
      );
      expect(find.text('NEW BEST WAVE!'), findsOneWidget);
      expect(find.text('Best wave'), findsOneWidget);
      expect(find.text('WAVE 3 CLEARED'), findsOneWidget);
    });

    testWidgets('move list shows the combo and this fighter direction', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      // Taurus needs DOWN (ComboSpecial.directions).
      await tester.pumpWidget(
        const MaterialApp(home: HowToPlayScreen(sign: 'taurus')),
      );
      expect(find.textContaining('Projectile special: DOWN'), findsOneWidget);
      expect(find.textContaining("Taurus's direction is DOWN"), findsOneWidget);
      expect(ComboSpecial.directionFor('taurus'), 'down');
    });
  });

  group('projectile entrypoint', () {
    testWidgets(
      'title -> ENDLESS -> fight -> direction LP HP LK fires the blast',
      (tester) async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel(
            'plugins.it_nomads.com/flutter_secure_storage',
          ),
          (call) async => null,
        );
        addTearDown(ArcadeFlow.resetForTest);
        tester.view.physicalSize = const Size(800, 360);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(navigatorKey: navigatorKey, home: const TitleScreen()),
        );
        await tester.pump();
        await tester.tap(find.text('ENDLESS'));
        await tester.pump();
        await tester.pump();
        await tester.tap(find.text('1 PLAYER'));
        await tester.pump();
        await tester.pump();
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
        final gotIt = find.text('GOT IT');
        if (gotIt.evaluate().isNotEmpty) {
          await tester.ensureVisible(gotIt);
          await tester.pumpAndSettle();
          await tester.tap(gotIt);
          await tester.pump();
          await tester.pump();
        }
        // VS splash auto-advances; then the 60-frame intro runs out.
        await tester.pump(const Duration(seconds: 3));
        await tester.pump();
        expect(find.byType(FighterScreen), findsOneWidget);
        // The ticker caps engine steps per frame, so walk the 60-frame
        // intro out in frame-sized pumps.
        for (var i = 0; i < 90; i++) {
          await tester.pump(const Duration(milliseconds: 17));
        }

        final state = tester.state(find.byType(FighterScreen)) as dynamic;
        final engine = state.engineForTest as MatchEngine;
        expect(engine.phase, MatchPhase.fight);
        // Aries (first pick) needs FORWARD; facing right at round start.
        expect(engine.p1.def.sign, 'aries');
        expect(ComboSpecial.directionFor('aries'), 'forward');
        engine.p1.meter = 100;

        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyDownEvent(key);
          await tester.pump(const Duration(milliseconds: 100));
          await tester.sendKeyUpEvent(key);
          await tester.pump(const Duration(milliseconds: 100));
        }

        await press(LogicalKeyboardKey.keyD); // forward
        await press(LogicalKeyboardKey.keyJ); // LP
        await press(LogicalKeyboardKey.keyU); // HP
        // LK completes the sequence; check within a few frames, before
        // the blast reaches the opponent and is consumed on hit.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyK);
        for (var i = 0; i < 3; i++) {
          await tester.pump(const Duration(milliseconds: 17));
        }
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyK);

        // specialsUsed only increments inside _fireCombo here (no S
        // press in this test), so it proves the blast fired; the
        // projectile itself may already have been consumed on hit if
        // the opponent closed the distance during the sequence.
        expect(engine.p1.specialsUsed, 1);
        expect(
          engine.projectiles.any((p) => p.specialId == ComboSpecial.blastId) ||
              engine.p2.hp < engine.p2.maxHp,
          isTrue,
          reason: 'combo blast should be live or already have hit',
        );
        expect(engine.p1.meter, lessThan(100));
        expect(tester.takeException(), isNull);
      },
    );
  });
}
