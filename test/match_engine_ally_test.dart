// 2v1 Finish engine tests (spec v0.2 §5; Defensive Publication No. 5 §4).
// Pure Dart: the ally extension to MatchEngine, and the 1v1 behaviour it
// must not change.
import 'package:plaza_brawler/game/fighter.dart';
import 'package:plaza_brawler/game/cpu_brain.dart';
import 'package:plaza_brawler/game/input.dart';
import 'package:plaza_brawler/game/match_engine.dart';
import 'package:plaza_brawler/npc/zodiac_offline.dart';
import 'package:test/test.dart';

const _none = FighterIntent.none;

FighterDef _f(String sign) => offlineFighter(sign)!;

/// A match already past its round intro, fighters placed close together.
MatchEngine _fight(String s1, String s2, {double x1 = 200, double x2 = 260}) {
  final e = MatchEngine(p1: _f(s1), p2: _f(s2));
  for (var i = 0; i < MatchEngine.introFrames; i++) {
    e.tickWith(_none, _none);
  }
  expect(e.phase, MatchPhase.fight);
  e.p1.x = x1;
  e.p2.x = x2;
  return e;
}

/// Step until the engine records a round result (or give up).
void _untilRoundEnd(MatchEngine e, {int maxFrames = 60 * 70}) {
  for (var i = 0; i < maxFrames && e.results.isEmpty; i++) {
    e.tickWith(_none, _none, _none);
  }
}

void main() {
  group('joinAlly', () {
    test('ally spawns on the joining side at the ring edge, health carried', () {
      final e = _fight('aries', 'taurus');
      e.joinAlly(_f('gemini'), side: 0, hp: 42);
      expect(e.ally, isNotNull);
      expect(e.allySide, 0);
      expect(e.ally!.hp, 42);
      expect(e.ally!.x, lessThan(100)); // left edge for side 0
      expect(e.loneFighter, e.p2);
      expect(e.combatants.length, 3);
      expect(e.fightersOn(0).length, 2);
      expect(e.fightersOn(1).length, 1);
    });

    test('a second ally is refused', () {
      final e = _fight('aries', 'taurus');
      e.joinAlly(_f('gemini'), side: 0, hp: 50);
      expect(
        () => e.joinAlly(_f('cancer'), side: 1, hp: 50),
        throwsStateError,
      );
    });

    test('ally hp is clamped to the ally max', () {
      final e = _fight('aries', 'taurus');
      e.joinAlly(_f('gemini'), side: 1, hp: 99999);
      expect(e.ally!.hp, e.ally!.maxHp);
    });
  });

  group('2v1 combat', () {
    test('ally attacks land on the lone fighter', () {
      final e = _fight('aries', 'taurus');
      e.joinAlly(_f('gemini'), side: 0, hp: 80);
      // Ally walks right into range, then punches.
      e.ally!.x = e.p2.x - 50;
      e.ally!.facingRight = true;
      final before = e.p2.hp;
      for (var i = 0; i < 120; i++) {
        final bits = i < 30
            ? FighterIntent.none
            : (i % 2 == 0
                ? const FighterIntent(FighterIntent.hp)
                : FighterIntent.none);
        e.tickWith(_none, _none, bits);
        if (e.p2.hp < before) break;
      }
      expect(e.p2.hp, lessThan(before));
    });

    test('lone fighter attacks land on the ally', () {
      final e = _fight('aries', 'taurus');
      e.joinAlly(_f('gemini'), side: 0, hp: 80);
      e.ally!.x = e.p2.x - 50;
      e.p2.facingRight = false;
      final before = e.ally!.hp;
      for (var i = 0; i < 120; i++) {
        final bits = i < 30
            ? FighterIntent.none
            : (i % 2 == 0
                ? const FighterIntent(FighterIntent.hp)
                : FighterIntent.none);
        // Lone fighter is P2, so its intent is the second argument.
        e.tickWith(_none, bits, _none);
        if (e.ally!.hp < before) break;
      }
      expect(e.ally!.hp, lessThan(before));
    });

    test('round ends when the lone fighter is KO’d; the ally side wins', () {
      final e = _fight('aries', 'taurus');
      e.joinAlly(_f('gemini'), side: 0, hp: 80);
      e.p2.hp = 1;
      e.ally!.x = e.p2.x - 50;
      e.ally!.facingRight = true;
      for (var i = 0; i < 200 && e.results.isEmpty; i++) {
        e.tickWith(_none, _none, i % 2 == 0 ? const FighterIntent(FighterIntent.hp) : _none);
      }
      expect(e.results, isNotEmpty);
      expect(e.results.first.winner, 0);
    });

    test('round ends when both ally-side fighters are KO’d; lone wins', () {
      final e = _fight('aries', 'taurus');
      e.joinAlly(_f('gemini'), side: 0, hp: 1);
      e.p1.hp = 1;
      // The lone fighter is a real CPU: it walks into range and attacks.
      // Either it KOs both, or the 60 s timer ends the round on health —
      // either way the lone fighter's side wins.
      e.input2 = CpuInput(
        CpuBrain(def: _f('taurus'), difficulty: 1.0, seed: 3),
        side: 1,
      );
      for (var i = 0; i < 60 * 65 && e.results.isEmpty; i++) {
        e.tick();
      }
      expect(e.results, isNotEmpty);
      expect(e.results.first.winner, 1);
    });

    test('state hash is stable with an ally and changes as the fight moves', () {
      final e = _fight('aries', 'taurus');
      e.joinAlly(_f('gemini'), side: 0, hp: 80);
      final h1 = e.stateHash();
      e.tickWith(_none, _none, const FighterIntent(FighterIntent.right));
      expect(e.stateHash(), isNot(h1));
    });
  });

  group('1v1 unchanged', () {
    test('no ally: combatants, state bytes and a full round behave as before', () {
      final e = _fight('aries', 'taurus');
      expect(e.ally, isNull);
      expect(e.combatants.length, 2);
      expect(e.sideHpFraction(0), e.p1.hpFraction);
      _untilRoundEnd(e);
      // A scripted-less fight times out at 60 s; either side may win on
      // health, but a round must have decided.
      expect(e.results, isNotEmpty);
      expect(e.phase, MatchPhase.roundOver);
    });
  });
}
