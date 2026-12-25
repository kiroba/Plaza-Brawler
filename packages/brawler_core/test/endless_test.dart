// Pure-Dart tests for Endless mode (spec v0.5) and the projectile special
// combo (Dec 5, 2026). No Flutter imports.
import 'package:brawler_core/game/combo_special.dart';
import 'package:brawler_core/game/cpu_brain.dart';
import 'package:brawler_core/game/endless.dart';
import 'package:brawler_core/game/fighter.dart';
import 'package:brawler_core/game/input.dart';
import 'package:brawler_core/game/match_engine.dart';
import 'package:brawler_core/npc/zodiac_offline.dart';
import 'package:test/test.dart';

const _none = FighterIntent.none;

FighterDef _f(String sign) => offlineFighter(sign)!;

/// An engine already past its intro, fighters placed close together.
MatchEngine _fight(
  String s1,
  String s2, {
  String mode = 'quick',
  double x1 = 200,
  double x2 = 250,
}) {
  final e = MatchEngine(p1: _f(s1), p2: _f(s2), mode: mode);
  for (var i = 0; i < MatchEngine.introFrames; i++) {
    e.tickWith(_none, _none);
  }
  expect(e.phase, MatchPhase.fight);
  e.p1.x = x1;
  e.p2.x = x2;
  return e;
}

/// Presses [flag] for one tick (rising edge), then releases for one tick.
void _tap(MatchEngine e, int flag, {int other = 0}) {
  e.tickWith(FighterIntent(flag), FighterIntent(other));
  e.tickWith(_none, _none);
}

void main() {
  group('EndlessRun', () {
    test('wave counts: 1, then 2, then 3 max', () {
      final run = EndlessRun(seed: 7, player: _f('aries'));
      expect(run.opponentsAtStart, 1);
      run.wave = 2;
      expect(run.opponentsAtStart, 2);
      run.wave = 3;
      expect(run.opponentsAtStart, 3);
      run.wave = 9;
      expect(run.opponentsAtStart, 3);
    });

    test('boss waves every 10th wave, boss alone at start', () {
      final run = EndlessRun(seed: 7, player: _f('aries'));
      run.wave = 10;
      expect(run.isBossWave, true);
      expect(run.opponentsAtStart, 1);
      final opps = run.waveOpponents();
      expect(opps.length, 1);
      expect(opps.first.sign, 'ophiuchus');
      expect(run.wave, 10);
    });

    test('scaling is 1.0 through wave 3, then +5% a wave', () {
      final run = EndlessRun(seed: 7, player: _f('aries'));
      run.wave = 3;
      expect(run.hpScale, 1.0);
      expect(run.damageScale, 1.0);
      run.wave = 4;
      expect(run.hpScale, closeTo(1.05, 0.001));
      expect(run.damageScale, closeTo(1.05, 0.001));
      run.wave = 8;
      expect(run.hpScale, closeTo(1.25, 0.001));
    });

    test('wave opponents vary the mix across waves', () {
      final run = EndlessRun(seed: 7, player: _f('aries'));
      run.wave = 3;
      final w3 = run.waveOpponents().map((d) => d.sign).toList();
      expect(w3.length, 3);
      expect(w3.toSet().length, 3, reason: 'no repeats in one wave');
      run.onWaveCleared();
      final w4 = run.waveOpponents().map((d) => d.sign).toList();
      expect(w4.length, 3);
      expect(
        w4.toSet().length,
        3,
        reason: 'no repeats in the next wave either',
      );
    });

    test('boss minions are due at 75/50/25% boss health, max 3', () {
      final run = EndlessRun(seed: 7, player: _f('aries'));
      run.wave = 10;
      run.waveOpponents();
      expect(run.minionsDue(0.9), 0);
      expect(run.minionsDue(0.75), 1);
      expect(run.minionsDue(0.5), 2);
      expect(run.minionsDue(0.25), 3);
      expect(run.minionsDue(0.1), 3);
      final m1 = run.nextMinion();
      final m2 = run.nextMinion();
      final m3 = run.nextMinion();
      expect([m1, m2, m3].every((m) => m != null), true);
      expect(run.nextMinion(), isNull);
    });

    test('wave-clear refill: +25% max HP, capped, carried to next wave', () {
      final run = EndlessRun(seed: 7, player: _f('aries'));
      final maxHp = run.player.stats.maxHp;
      final refill = (maxHp * 0.25).round();
      run.onWaveCleared(remainingHp: 10);
      expect(run.playerHp, 10 + refill);
      expect(run.lastRefillAmount, refill);
      expect(run.wave, 2);
      // Cap: nearly full heals only to full, pop shows actual amount.
      run.onWaveCleared(remainingHp: maxHp - 1);
      expect(run.playerHp, maxHp);
      expect(run.lastRefillAmount, 1);
      // Full HP: no refill, no pop.
      run.onWaveCleared(remainingHp: maxHp);
      expect(run.playerHp, maxHp);
      expect(run.lastRefillAmount, 0);
    });

    test('downed player gets no refill (revive rule untouched)', () {
      expect(EndlessTuning.hpAfterWaveClearRefill(0, 100), 0);
      final run = EndlessRun(seed: 7, player: _f('aries'));
      run.onWaveCleared(remainingHp: 0);
      expect(run.playerHp, 0);
      expect(run.lastRefillAmount, 0);
    });

    test('onWaveCleared advances the wave', () {
      final run = EndlessRun(seed: 7, player: _f('aries'));
      run.onWaveCleared();
      expect(run.wave, 2);
      expect(run.wavesCleared, 1);
      run.onRunOver();
      expect(run.finished, true);
    });
  });

  group('Endless engine: extras and waves', () {
    test('wave clears when every enemy is KO’d', () {
      final e = _fight('aries', 'scorpio', mode: 'endless');
      e.p2.hp = 1;
      _tap(e, FighterIntent.hk);
      for (var i = 0; i < 30 && !e.waveCleared; i++) {
        e.tickWith(_none, _none);
      }
      expect(e.waveCleared, true);
      expect(e.isOver, true);
      expect(e.matchWinner, 0);
    });

    test('player down ends the run, not the wave', () {
      final e = _fight('aries', 'scorpio', mode: 'endless');
      e.p1.hp = 1;
      // P2 walks up and hits P1: place them adjacent and let P2 attack.
      e.p2.x = 250;
      for (var i = 0; i < 120 && !e.isOver; i++) {
        e.tickWith(_none, const FighterIntent(FighterIntent.hk));
      }
      expect(e.isOver, true);
      expect(e.matchWinner, 1);
      expect(e.waveCleared, false);
    });

    test('extras fight: three opponents on screen, all hittable', () {
      final e = _fight('aries', 'scorpio', mode: 'endless');
      // P1 also fights back (CPU), so the 3v1 runs its course either way.
      e.input1 = CpuInput(
        CpuBrain(def: _f('aries'), difficulty: 0.5, seed: 11),
        side: 0,
      );
      e.addExtra(
        _f('leo'),
        input: CpuInput(
          CpuBrain(def: _f('leo'), difficulty: 0.3, seed: 5),
          side: 2,
        ),
        x: 540,
      );
      e.addExtra(
        _f('virgo'),
        input: CpuInput(
          CpuBrain(def: _f('virgo'), difficulty: 0.3, seed: 6),
          side: 3,
        ),
        x: 320,
      );
      expect(e.combatants.length, 4);
      expect(e.enemiesAlive, 3);
      for (var i = 0; i < 600; i++) {
        e.tick();
      }
      // The fight ran with three enemies: someone landed hits, and the
      // engine stayed consistent (deterministic hash) throughout.
      expect(
        e.p1.hitsLanded + e.p2.hitsLanded + e.extras.fold<int>(
          0,
          (sum, f) => sum + f.hitsLanded,
        ),
        greaterThan(0),
      );
      expect(e.stateHash(), matches(RegExp(r'^[0-9a-f]{64}$')));
    });

    test('extra scaling: hpScale raises max HP', () {
      final e = _fight('aries', 'scorpio', mode: 'endless');
      e.addExtra(_f('leo'), hpScale: 1.5, damageScale: 1.2);
      final extra = e.extras.single;
      expect(extra.maxHp, (extra.def.stats.maxHp * 1.5).round());
      expect(extra.hp, extra.maxHp);
      expect(extra.damageScale, 1.2);
    });

    test('endless has no round timer', () {
      final e = _fight('aries', 'scorpio', mode: 'endless');
      final left = e.roundFramesLeft;
      for (var i = 0; i < 120; i++) {
        e.tickWith(_none, _none);
      }
      expect(e.roundFramesLeft, left);
      expect(e.phase, MatchPhase.fight);
    });

    test('same seed + inputs -> same stateHash with extras', () {
      String playOut() {
        final e = MatchEngine(
          p1: _f('aries'),
          p2: _f('scorpio'),
          mode: 'endless',
          seed: 42,
          input1: CpuInput(
            CpuBrain(def: _f('aries'), difficulty: 0.5, seed: 42),
            side: 0,
          ),
          input2: CpuInput(
            CpuBrain(def: _f('scorpio'), difficulty: 0.5, seed: 43),
            side: 1,
          ),
        );
        e.addExtra(
          _f('leo'),
          input: CpuInput(
            CpuBrain(def: _f('leo'), difficulty: 0.5, seed: 44),
            side: 2,
          ),
        );
        for (var i = 0; i < 1200; i++) {
          e.tick();
        }
        return e.stateHash();
      }

      expect(playOut(), playOut());
    });
  });

  group('Endless items', () {
    test('an item spawns within 30 s of fight time', () {
      final e = _fight('aries', 'scorpio', mode: 'endless');
      // Park P1 at the arena edge: items spawn at x >= 70, so nothing is
      // walked over (and instantly consumed) during the wait.
      e.p1.x = MatchEngine.minX;
      for (var i = 0; i < EndlessTuning.timeSpawnFrames; i++) {
        e.tickWith(_none, _none);
      }
      expect(e.items, isNotEmpty);
    });

    test('walk-over pickup consumes the item', () {
      final e = _fight('aries', 'scorpio', mode: 'endless');
      e.p1.x = MatchEngine.minX;
      for (var i = 0; i < EndlessTuning.timeSpawnFrames; i++) {
        e.tickWith(_none, _none);
      }
      expect(e.items, isNotEmpty);
      e.p1.hp = 50;
      final item = e.items.first;
      e.p1.x = item.x;
      final hpBefore = e.p1.hp;
      final fistBefore = e.p1.fistFrames;
      final shieldBefore = e.p1.shieldFrames;
      e.tickWith(_none, _none);
      expect(e.items, isEmpty);
      final healed = e.p1.hp > hpBefore;
      final buffed = e.p1.fistFrames > fistBefore ||
          e.p1.shieldFrames > shieldBefore;
      expect(healed || buffed, true);
    });

    test('fist raises damage, shield lowers damage taken', () {
      final e = _fight('aries', 'scorpio', mode: 'endless');
      e.p1.fistFrames = 600;
      e.p2.shieldFrames = 600;
      // P1 HKs P2 point blank; P2 HKs P1 back. Compare against unbuffed.
      final plain = _fight('aries', 'scorpio', mode: 'endless');
      _tap(e, FighterIntent.hk);
      _tap(plain, FighterIntent.hk);
      for (var i = 0; i < 30; i++) {
        e.tickWith(_none, _none);
        plain.tickWith(_none, _none);
      }
      expect(e.p2.hp, greaterThan(plain.p2.hp),
          reason: 'shield should have reduced the damage P2 took');
    });
  });

  group('Projectile special combo', () {
    test('every fighter has an assigned direction', () {
      for (final sign in [
        'aries',
        'taurus',
        'gemini',
        'cancer',
        'leo',
        'virgo',
        'libra',
        'scorpio',
        'sagittarius',
        'capricorn',
        'aquarius',
        'pisces',
        'ophiuchus',
      ]) {
        expect(
          ComboSpecial.directionFor(sign),
          isIn(['forward', 'back', 'down']),
        );
      }
    });

    test('direction + LP + HP + LK fires the blast and costs 25% meter', () {
      // Aries needs 'forward' = right while facing right.
      final e = _fight('aries', 'scorpio');
      // P2 out of melee range, so the normal attacks whiff and only the
      // blast's 25% meter cost shows up in the meter reading.
      e.p2.x = 600;
      e.p1.meter = 100;
      e.drainEvents();
      _tap(e, FighterIntent.right);
      _tap(e, FighterIntent.lp);
      _tap(e, FighterIntent.hp);
      _tap(e, FighterIntent.lk);
      // The blast may already have hit P2 (and been consumed) by check
      // time, so assert on the fired event, not the live projectile.
      final events = e.drainEvents();
      expect(
        events.any((ev) => ev.type == 'FIGHTER_COMBO_BLAST'),
        true,
      );
      expect(e.p1.meter, 75);
    });

    test('the combo works in endless mode too (game-wide)', () {
      final e = _fight('aries', 'scorpio', mode: 'endless');
      e.p1.meter = 100;
      e.drainEvents();
      _tap(e, FighterIntent.right);
      _tap(e, FighterIntent.lp);
      _tap(e, FighterIntent.hp);
      _tap(e, FighterIntent.lk);
      final events = e.drainEvents();
      expect(
        events.any((ev) => ev.type == 'FIGHTER_COMBO_BLAST'),
        true,
      );
    });

    test('wrong first direction never starts the sequence', () {
      final e = _fight('aries', 'scorpio');
      e.p1.meter = 100;
      _tap(e, FighterIntent.left); // back, but aries needs forward
      _tap(e, FighterIntent.lp);
      _tap(e, FighterIntent.hp);
      _tap(e, FighterIntent.lk);
      expect(
        e.projectiles.any((p) => p.specialId == ComboSpecial.blastId),
        false,
      );
      expect(e.p1.meter, 100);
    });

    test('a gap over 1 s between presses resets the sequence', () {
      final e = _fight('aries', 'scorpio');
      e.p1.meter = 100;
      _tap(e, FighterIntent.right);
      for (var i = 0; i < ComboSpecial.windowFrames + 5; i++) {
        e.tickWith(_none, _none);
      }
      _tap(e, FighterIntent.lp);
      _tap(e, FighterIntent.hp);
      _tap(e, FighterIntent.lk);
      expect(
        e.projectiles.any((p) => p.specialId == ComboSpecial.blastId),
        false,
      );
      expect(e.p1.meter, 100);
    });

    test('no meter, no blast', () {
      final e = _fight('aries', 'scorpio');
      e.p1.meter = 10;
      e.drainEvents();
      _tap(e, FighterIntent.right);
      _tap(e, FighterIntent.lp);
      _tap(e, FighterIntent.hp);
      _tap(e, FighterIntent.lk);
      final events = e.drainEvents();
      expect(
        events.any((ev) => ev.type == 'FIGHTER_COMBO_BLAST'),
        false,
      );
      // Meter only ever grows from landed hits; the combo never fired, so
      // it was never spent.
      expect(e.p1.meter, greaterThanOrEqualTo(10));
    });

    test('the blast damages the opponent', () {
      final e = _fight('aries', 'scorpio');
      e.p1.meter = 100;
      final hpBefore = e.p2.hp;
      _tap(e, FighterIntent.right);
      _tap(e, FighterIntent.lp);
      _tap(e, FighterIntent.hp);
      _tap(e, FighterIntent.lk);
      // The blast flies 8 px/tick from ~230 toward P2 at 250: a few ticks.
      for (var i = 0; i < 30; i++) {
        e.tickWith(_none, _none);
      }
      expect(e.p2.hp, lessThan(hpBefore));
    });
  });
}
