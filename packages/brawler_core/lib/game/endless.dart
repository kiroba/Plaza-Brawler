// Endless mode run state (spec v0.5, Dec 5, 2026). Pure Dart.
// Real: wave after wave, +1 opponent per wave to a max of 3 on screen;
// after wave 3, opponent health and damage keep rising each wave and the
// fighter mix varies. Items spawn every 30 s and every 5th opponent; which
// item spawns varies and fist/shield durations vary too. A boss wave comes
// every 10th wave — Ophiuchus first, spawning up to 3 mini fighters, and
// boss + minions breaks the 3-max on purpose. A run has no final win: it
// ends when the player is down (1P) or both players are down (2P).
import 'dart:math';

import '../npc/zodiac_offline.dart';
import 'fighter.dart';

/// Tuning values chosen at build (Dec 5, 2026). Every one is a starting
/// value — the spec rules the shape, the numbers are for Kiro to tweak.
class EndlessTuning {
  EndlessTuning._();

  /// After wave 3: +5% HP and +5% damage per wave.
  static const double hpPerWave = 0.05;
  static const double damagePerWave = 0.05;

  /// Item effects: small heart +15 HP, big heart +40 HP, fist +25% damage
  /// while active, shield −25% damage taken while active.
  static const int smallHeartHeal = 15;
  static const int bigHeartHeal = 40;
  static const double fistDamageBonus = 1.25;
  static const double shieldDamageTaken = 0.75;

  /// Fist/shield duration: random 8–16 s per pickup (480–960 ticks).
  static const int buffMinFrames = 8 * 60;
  static const int buffMaxFrames = 16 * 60;

  /// Item spawn: every 30 s (1800 ticks) and every 5th opponent KO'd.
  static const int timeSpawnFrames = 30 * 60;
  static const int killSpawnEvery = 5;

  /// Boss minions are smaller versions of the fighters: 60% HP, 70% damage.
  static const double minionHpScale = 0.6;
  static const double minionDamageScale = 0.7;

  /// Pickup: walk over the item, within 30 px, grounded.
  static const double pickupRange = 30;

  /// Wave-clear refill (Kiro, Dec 22, 2026): a standing player regains
  /// 25% of max HP between Endless waves, capped at full. HP otherwise
  /// carries across waves — the refill is the only between-wave heal.
  static const double waveClearRefillFraction = 0.25;

  /// HP after the wave-clear refill. A downed player (0 HP) gets nothing:
  /// the co-op revive rule (back at 50% when the partner completes the
  /// wave) is unchanged and lives outside this refill.
  static int hpAfterWaveClearRefill(int currentHp, int maxHp) {
    if (currentHp <= 0 || maxHp <= 0) return currentHp < 0 ? 0 : currentHp;
    final refill = (maxHp * waveClearRefillFraction).round();
    final healed = currentHp + refill;
    return healed > maxHp ? maxHp : healed;
  }

  /// CPU difficulty for a wave: 0.25 rising 0.05 per wave, capped at 0.9;
  /// the boss is always 1.0.
  static double difficultyForWave(int wave, {bool boss = false}) {
    if (boss) return 1.0;
    return (0.25 + 0.05 * (wave - 1)).clamp(0.0, 0.9).toDouble();
  }
}

/// The four Endless items (spec §4). Hearts heal on pickup; fist and
/// shield are timed buffs whose durations vary per pickup.
enum EndlessItemKind { smallHeart, bigHeart, fist, shield }

/// One item lying on the arena floor, waiting to be walked over.
class EndlessItem {
  final EndlessItemKind kind;

  /// Centre x in arena px.
  final double x;

  const EndlessItem({required this.kind, required this.x});

  /// Display name for the HUD / end screens.
  String get name => switch (kind) {
    EndlessItemKind.smallHeart => 'Small Heart',
    EndlessItemKind.bigHeart => 'Big Heart',
    EndlessItemKind.fist => 'Fist',
    EndlessItemKind.shield => 'Shield',
  };

  /// Glyph drawn on the arena floor.
  String get glyph => switch (kind) {
    EndlessItemKind.smallHeart => '♥',
    EndlessItemKind.bigHeart => '♥',
    EndlessItemKind.fist => '✦',
    EndlessItemKind.shield => '⬢',
  };

  /// ARGB colour for the glyph (big heart is larger as well as redder).
  int get color => switch (kind) {
    EndlessItemKind.smallHeart => 0xFFFF8FA3,
    EndlessItemKind.bigHeart => 0xFFFF1744,
    EndlessItemKind.fist => 0xFFFF9100,
    EndlessItemKind.shield => 0xFF40C4FF,
  };

  /// Draw size in arena px (big heart stands out).
  double get size => kind == EndlessItemKind.bigHeart ? 26 : 18;
}

class EndlessRun {
  final int seed;
  final FighterDef player;

  /// 1-based wave number. Wave 1 is the first fight.
  int wave = 1;

  /// Waves cleared so far (the run's length).
  int wavesCleared = 0;

  /// Opponents beaten in total, across all waves.
  int opponentsBeaten = 0;

  /// True once the run is over (player down in 1P; both down in 2P).
  bool finished = false;

  /// Player HP carried into the next wave (null = fresh run, full HP).
  /// Set by [onWaveCleared] from the HP left standing at wave end, plus
  /// the wave-clear refill. The fight screen starts P1 at this HP.
  int? playerHp;

  /// HP actually regained at the last wave clear (0 when already full),
  /// so the transition can show a visible "+HP" pop.
  int lastRefillAmount = 0;

  /// Signs of the previous wave's opponents, so the next wave varies the
  /// mix instead of repeating the same fighters.
  List<String> _lastWaveSigns = const [];

  /// The three minion signs for the current boss wave, rolled at wave
  /// start so the wave is deterministic from its seed.
  List<String> _minionSigns = const [];

  /// Minions already spawned this boss wave (0..3).
  int minionsSpawned = 0;

  EndlessRun({required this.seed, required this.player});

  /// A boss wave comes every 10th wave.
  bool get isBossWave => wave % 10 == 0;

  /// Opponents on screen at wave start: 1 on wave 1, 2 on wave 2, 3 from
  /// wave 3 on — except a boss wave, which starts with the boss alone and
  /// grows minions as the fight goes on.
  int get opponentsAtStart =>
      isBossWave ? 1 : (wave == 1 ? 1 : wave == 2 ? 2 : 3);

  /// HP scale for this wave's opponents: 1.0 through wave 3, then +5% a wave.
  double get hpScale =>
      wave <= 3 ? 1.0 : 1.0 + EndlessTuning.hpPerWave * (wave - 3);

  /// Damage scale for this wave's opponents: same ramp as [hpScale].
  double get damageScale =>
      wave <= 3 ? 1.0 : 1.0 + EndlessTuning.damagePerWave * (wave - 3);

  /// CPU difficulty for this wave's opponents.
  double get difficulty =>
      EndlessTuning.difficultyForWave(wave, boss: isBossWave);

  /// Per-wave seed (also the OmniMind seed for this wave's opponents).
  int get fightSeed => seed + wave * 7919;

  /// The fighter defs the wave starts with. Regular waves draw from the
  /// 12 signs, varied from the previous wave; a boss wave is Ophiuchus
  /// alone (minions join mid-fight, see [minionsDue]).
  List<FighterDef> waveOpponents() {
    if (isBossWave) {
      _minionSigns = _rollMinions();
      minionsSpawned = 0;
      return [bossFighter()];
    }
    final rng = Random(fightSeed);
    final pool = [...zodiacSigns]..shuffle(rng);
    var picked = pool.take(opponentsAtStart).toList();
    // Vary the mix: never repeat the previous wave's exact set.
    if (_setEquals(picked, _lastWaveSigns) && pool.length > picked.length) {
      picked = [...picked.sublist(1), pool[picked.length]];
    }
    _lastWaveSigns = picked;
    return [for (final s in picked) offlineFighter(s)!];
  }

  /// Three minion signs for a boss wave, rolled from the wave seed.
  List<String> _rollMinions() {
    final rng = Random(fightSeed ^ 0xB055);
    final pool = [...zodiacSigns]..shuffle(rng);
    return pool.take(3).toList();
  }

  /// Minions the boss should have spawned by now: one at 75%, 50% and 25%
  /// of his health (max 3). The fight screen calls this after each engine
  /// step and spawns what is due. Starting behaviour, not ruled.
  int minionsDue(double bossHpFraction) {
    if (!isBossWave) return 0;
    var due = 0;
    if (bossHpFraction <= 0.75) due = 1;
    if (bossHpFraction <= 0.50) due = 2;
    if (bossHpFraction <= 0.25) due = 3;
    return due;
  }

  /// The next minion def to spawn (null when all three are out).
  FighterDef? nextMinion() {
    if (minionsSpawned >= 3) return null;
    final def = offlineFighter(_minionSigns[minionsSpawned])!;
    minionsSpawned++;
    return def;
  }

  /// Call when a wave is cleared: the next wave begins. [remainingHp] is
  /// the standing player's HP at wave end; it carries into the next wave
  /// plus the 25% refill (capped). Omitting it keeps the legacy behaviour
  /// (no carry recorded).
  void onWaveCleared({int? remainingHp}) {
    if (remainingHp != null) {
      final maxHp = player.stats.maxHp;
      final healed = EndlessTuning.hpAfterWaveClearRefill(remainingHp, maxHp);
      lastRefillAmount = healed - remainingHp;
      playerHp = healed;
    }
    wavesCleared++;
    wave++;
  }

  /// Call when an opponent is beaten (for the end screen count).
  void onOpponentKo() {
    opponentsBeaten++;
  }

  /// Call when the run ends (player down in 1P; both down in 2P).
  void onRunOver() {
    finished = true;
  }

  static bool _setEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    final sa = {...a}, sb = {...b};
    return sa.length == sb.length && sa.containsAll(sb);
  }
}
