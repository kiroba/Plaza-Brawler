// The projectile special combo (Dec 5, 2026): the first special combo in
// the game, and game-wide — it lives in every mode, not Endless-only. Pure Dart.
//
// Input: a direction, then LP, HP, LK in that order, at most 1 second
// between presses. Costs 25% of the special meter and fires a projectile
// for moderate damage. Each fighter has a different direction, randomly
// assigned at build and fixed per fighter — this table IS that assignment
// (Dec 5, 2026; tweak the mapping, never the rule).
import 'moves.dart';
import 'specials.dart';

class ComboSpecial {
  ComboSpecial._();

  /// The projectile this combo fires.
  static const String blastId = 'combo_blast';

  /// Meter cost: 25% of a full bar.
  static const int meterCost = Moves.meterMax ~/ 4;

  /// Max frames between presses in the sequence (1 second at 60 Hz).
  static const int windowFrames = 60;

  /// The combo projectile: 16 base damage (moderate), 8 px/tick, 60 ticks
  /// of life. It is a plain projectile — no pull, no zone.
  static const SpecialDef blast = SpecialDef(
    id: blastId,
    name: 'Combo Blast',
    element: 'all',
    kind: SpecialKind.projectilePull,
    move: MoveData(
      id: blastId,
      startup: 0,
      active: 1,
      recovery: 0,
      damage: 16,
      range: 24,
      reachUp: 60,
    ),
    projectileSpeed: 8,
    projectileLife: 60,
  );

  /// The direction each fighter needs first, by sign. 'forward' = toward
  /// the opponent, 'back' = away, 'down' = crouch held. Assigned randomly
  /// at build (Dec 5, 2026), fixed per fighter — the same fighter always
  /// needs the same direction.
  static const Map<String, String> directions = {
    'aries': 'forward',
    'taurus': 'down',
    'gemini': 'back',
    'cancer': 'forward',
    'leo': 'down',
    'virgo': 'back',
    'libra': 'forward',
    'scorpio': 'down',
    'sagittarius': 'back',
    'capricorn': 'forward',
    'aquarius': 'down',
    'pisces': 'back',
    'ophiuchus': 'forward',
  };

  /// The direction [sign] needs first ('forward' when the sign is unknown).
  static String directionFor(String sign) =>
      directions[sign.trim().toLowerCase()] ?? 'forward';
}
