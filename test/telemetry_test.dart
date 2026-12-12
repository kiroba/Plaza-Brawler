// TEMP DEBUG telemetry (Dec 6, 2026): the recorder caps the CPU log at 8 and
// collapses repeats, OmniMind generate-asset calls are classified (manifest /
// 400 / timeout / no node / bad manifest), CpuBrain decisions land in the log
// during a real engine run, and the overlay renders both lanes.
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plaza_brawler/game/cpu_brain.dart';
import 'package:plaza_brawler/game/fighter.dart';
import 'package:plaza_brawler/game/input.dart';
import 'package:plaza_brawler/game/match_engine.dart';
import 'package:plaza_brawler/game/telemetry.dart';
import 'package:plaza_brawler/net/omnimind_client.dart';
import 'package:plaza_brawler/npc/zodiac_offline.dart';
import 'package:plaza_brawler/screens/telemetry_overlay.dart';

FighterDef _f(String sign) => offlineFighter(sign)!;

OmniMindClient _with(
  Future<http.Response> Function(http.Request) h, {
  Duration timeout = const Duration(milliseconds: 1500),
}) => OmniMindClient(client: MockClient(h), timeout: timeout);

Map<String, dynamic> _manifest() => {
  'status': 'success',
  'data': {
    'traits': {
      'sign': 'scorpio',
      'element': 'water',
      'modality': 'fixed',
      'archetype': 'shade',
      'temperament': ['intense'],
      'stats': {'power': 8, 'agility': 6, 'wit': 6, 'resolve': 8},
    },
  },
};

void main() {
  group('FightTelemetry recorder', () {
    test('CPU log caps at 8, newest last', () {
      fightTelemetry.reset();
      for (var i = 0; i < 12; i++) {
        fightTelemetry.recordCpu(i * 20, 1, 'LP$i');
      }
      final log = fightTelemetry.cpuDecisions;
      expect(log, hasLength(8));
      expect(log.first.label, 'LP4');
      expect(log.last.label, 'LP11');
    });

    test('consecutive repeats collapse; a repeat after a pause records', () {
      fightTelemetry.reset();
      fightTelemetry.recordCpu(10, 1, 'LP');
      fightTelemetry.recordCpu(12, 1, 'LP');
      expect(fightTelemetry.cpuDecisions, hasLength(1));
      fightTelemetry.recordCpu(30, 1, 'LP');
      expect(fightTelemetry.cpuDecisions, hasLength(2));
    });

    test('labels: presses win, empty intent is nothing', () {
      expect(cpuDecisionLabel(FighterIntent.none), '');
      expect(
        cpuDecisionLabel(
          const FighterIntent(FighterIntent.lp | FighterIntent.right),
        ),
        'LP',
      );
      expect(
        cpuDecisionLabel(const FighterIntent(FighterIntent.block)),
        'BLOCK',
      );
      expect(
        cpuDecisionLabel(const FighterIntent(FighterIntent.special)),
        'SPECIAL',
      );
    });

    test('last OmniMind call is kept, one deep', () {
      fightTelemetry.reset();
      fightTelemetry.recordOmniMind(
        sign: 'aries',
        seed: 1,
        latencyMs: 12,
        outcome: 'no node',
      );
      fightTelemetry.recordOmniMind(
        sign: 'scorpio',
        seed: 7,
        latencyMs: 40,
        outcome: 'manifest received',
      );
      final c = fightTelemetry.lastOmniMindCall!;
      expect(c.sign, 'scorpio');
      expect(c.seed, 7);
      expect(c.outcome, 'manifest received');
    });
  });

  group('OmniMind call classification', () {
    setUp(fightTelemetry.reset);

    test('success -> manifest received', () async {
      final c = _with(
        (_) async => http.Response(jsonEncode(_manifest()), 200),
      );
      await c.generateNpc('scorpio', 7);
      expect(
        fightTelemetry.lastOmniMindCall!.outcome,
        'manifest received',
      );
    });

    test('400 -> 400 bad sign/seed', () async {
      final c = _with((_) async => http.Response('bad seed', 400));
      await c.generateNpc('scorpio', 7);
      expect(
        fightTelemetry.lastOmniMindCall!.outcome,
        '400 bad sign/seed',
      );
    });

    test('200 without a manifest -> bad manifest', () async {
      final c = _with((_) async => http.Response('{}', 200));
      await c.generateNpc('scorpio', 7);
      expect(fightTelemetry.lastOmniMindCall!.outcome, 'bad manifest');
    });

    test('refused connection -> no node', () async {
      final c = _with((_) async {
        throw const SocketException('Connection refused');
      });
      await c.generateNpc('scorpio', 7);
      expect(fightTelemetry.lastOmniMindCall!.outcome, 'no node');
    });

    test('slow reply past the timeout -> timeout', () async {
      final c = _with(
        (_) => Future.delayed(
          const Duration(seconds: 5),
          () => http.Response(jsonEncode(_manifest()), 200),
        ),
        timeout: const Duration(milliseconds: 50),
      );
      await c.generateNpc('scorpio', 7);
      expect(fightTelemetry.lastOmniMindCall!.outcome, 'timeout');
    });
  });

  group('CpuBrain recording in a real engine run', () {
    test('decisions land in the log, capped at 8', () {
      fightTelemetry.reset();
      final e = MatchEngine(
        p1: _f('aries'),
        p2: _f('scorpio'),
        seed: 42,
        input1: CpuInput(
          CpuBrain(def: _f('aries'), difficulty: 0.6, seed: 42),
          side: 0,
        ),
        input2: CpuInput(
          CpuBrain(def: _f('scorpio'), difficulty: 0.6, seed: 43),
        ),
      );
      for (var i = 0; i < 600; i++) {
        e.tick();
      }
      final log = fightTelemetry.cpuDecisions;
      expect(log, isNotEmpty);
      expect(log.length, lessThanOrEqualTo(8));
      expect(log.every((d) => d.label.isNotEmpty), isTrue);
    });
  });

  testWidgets('overlay renders both lanes', (tester) async {
    fightTelemetry.reset();
    fightTelemetry.recordOmniMind(
      sign: 'scorpio',
      seed: 7,
      latencyMs: 42,
      outcome: 'manifest received',
    );
    fightTelemetry.recordCpu(120, 1, 'LP');
    final e = MatchEngine(p1: _f('aries'), p2: _f('scorpio'), seed: 7);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TelemetryOverlay(engine: e, difficulty: 0.6),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('TEMP DEBUG'), findsOneWidget);
    expect(find.textContaining('Node: offline'), findsOneWidget);
    expect(find.textContaining('Token: no'), findsOneWidget);
    expect(
      find.textContaining('scorpio/7 · 42ms · manifest received'),
      findsOneWidget,
    );
    expect(find.textContaining('Opponent: Offline'), findsOneWidget);
    expect(find.textContaining('Difficulty: 0.60'), findsOneWidget);
    expect(find.textContaining('f120 P2 LP'), findsOneWidget);
  });
}
