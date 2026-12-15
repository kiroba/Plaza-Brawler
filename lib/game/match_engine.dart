// Plaza Brawler match engine (spec 4.3). Pure Dart, fixed 60 Hz tick, no Flutter imports.
// Real: movement, jump, the four attacks (HP/LP/HK/LK) with the high/low block rule, crouch,
// block/special frame data, chip damage, guard break, meter, the four
// element specials (incl. the Undertow projectile), best-of-3 rounds with a 60 s timer, match summary
// events and a deterministic stateBytes()/stateHash() for lockstep later.
// Started from Gemini's match_engine.dart; numbers and hit logic were brought in line with the spec.
// Endless (Dec 5, 2026): the same engine also runs waves — extra opponents
// on screen at once (up to 3, boss + minions past that), ground items, and
// the game-wide projectile special combo. In endless mode there are no
// rounds and no round timer: a wave ends when every enemy is KO'd.
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'combo_special.dart';
import 'endless.dart';
import 'fighter.dart';
import 'input.dart';
import 'moves.dart';
import 'specials.dart';

enum MatchPhase { intro, fight, roundOver, matchOver }

/// A special's projectile in flight (S4: Undertow, Riptide, Ebb, Fissure's
/// ground crack, Backdraft's stationary burst). [speed] is px per tick.
class Projectile {
  final int owner;
  final String specialId;
  double x;
  final double y;
  final int dir;
  final double speed;
  int life;

  /// True when the 2v1 ally cast this (the attacker state is the ally,
  /// not the main fighter of the owner's side).
  final bool fromAlly;

  Projectile({
    required this.owner,
    required this.specialId,
    required this.x,
    required this.y,
    required this.dir,
    required this.speed,
    required this.life,
    this.fromAlly = false,
  });
}

/// A Whirlpool zone on the ground (S4, Water down): drags the opponent
/// toward its centre while it lasts, then bursts.
class WhirlpoolZone {
  final int owner;
  double x;
  int framesLeft;

  /// True when the 2v1 ally cast this (see [Projectile.fromAlly]).
  final bool fromAlly;

  WhirlpoolZone({
    required this.owner,
    required this.x,
    required this.framesLeft,
    this.fromAlly = false,
  });
}

/// How one round ended.
class RoundResult {
  final int round;

  /// 0 = P1, 1 = P2, null = draw.
  final int? winner;
  final bool ko;
  final int winnerHp;
  final int winnerMaxHp;
  final int framesLeft;

  const RoundResult({
    required this.round,
    required this.winner,
    required this.ko,
    required this.winnerHp,
    required this.winnerMaxHp,
    required this.framesLeft,
  });

  bool get timeout => !ko;
  bool get perfect => winner != null && winnerHp == winnerMaxHp;
  int get secondsLeft => framesLeft ~/ 60;

  Map<String, dynamic> toJson() => {
    'round': round,
    'winner': winner == null ? 'draw' : (winner == 0 ? 'p1' : 'p2'),
    'ko': ko,
    'winner_hp': winnerHp,
    'seconds_left': secondsLeft,
    'perfect': perfect,
  };
}

/// A signed-event-worthy moment: FIGHTER_MATCH_START, FIGHTER_ROUND_END, FIGHTER_MATCH_END.
/// (No per-hit events: hit counts live in the match summary.)
class MatchEvent {
  final String type;
  final Map<String, dynamic> payload;
  const MatchEvent(this.type, this.payload);
}

/// One visual cue for the art layer (hit flash, shake). Not part of the game state or its hash.
class HitFx {
  final int defender;
  final bool blocked;
  final bool heavy;
  final bool special;
  final bool guardBreak;
  final bool ko;
  final bool throwHit;
  final bool throwTech;
  final bool elementalFinish;
  const HitFx({
    required this.defender,
    required this.blocked,
    required this.heavy,
    required this.special,
    this.guardBreak = false,
    this.ko = false,
    this.throwHit = false,
    this.throwTech = false,
    this.elementalFinish = false,
  });
}

/// Read-only view of the match handed to InputSources and the UI each tick.
class MatchSnapshot {
  final MatchEngine _e;
  MatchSnapshot(this._e);

  int get frame => _e.frame;
  MatchPhase get phase => _e.phase;
  int get round => _e.round;
  int get roundFramesLeft => _e.roundFramesLeft;
  int get secondsLeft => (_e.roundFramesLeft + 59) ~/ 60;

  /// Combatant by index: 0 is P1, 1 is P2, 2+ are the Endless extras.
  FighterState fighterAt(int index) => _e.fighterAt(index);

  FighterState fighter(int side) => _e.fighterAt(side);

  /// The opponent of [side]: P2 for P1, P1 for everyone else (the extras
  /// all fight the player).
  FighterState opponentOf(int side) => side == 0 ? _e.p2 : _e.p1;

  /// The 2v1 ally in this engine, or null in a plain 1v1 duel.
  FighterState? get ally => _e.ally;

  /// Every fighter in this engine, P1 first.
  List<FighterState> get combatants => _e.combatants;

  /// The Endless extra opponents (empty in a 1v1).
  List<FighterState> get extras => List.unmodifiable(_e.extras);

  /// The Endless items on the arena floor (empty outside endless mode).
  List<EndlessItem> get items => List.unmodifiable(_e.items);

  List<Projectile> get projectiles => List.unmodifiable(_e.projectiles);
  int wins(int side) => _e.wins[side];
  double distance() => (_e.p1.x - _e.p2.x).abs();
}

class _Hit {
  final int attacker;
  final FighterState a;
  final FighterState d;
  final MoveData move;
  final bool unblockable;
  final bool special;
  final bool heavy;

  /// Direction the hit pushes the defender (+1 right, -1 left).
  final int dir;
  final double pull;
  final double originX;
  final bool melee;

  /// Blocked hits this hit counts as toward a guard break (Landslide: 2).
  final int guardWeight;
  const _Hit({
    required this.attacker,
    required this.a,
    required this.d,
    required this.move,
    required this.dir,
    required this.originX,
    this.unblockable = false,
    this.special = false,
    this.heavy = false,
    this.pull = 0,
    this.melee = true,
    this.guardWeight = 1,
  });
}

class MatchEngine {
  static const double arenaWidth = 640;
  static const double arenaHeight = 360;
  static const double minX = 30;
  static const double maxX = arenaWidth - 30;
  static const double gravity = 0.6;
  static const double minSpacing = 40;
  static const double startX1 = 200;
  static const double startX2 = 440;
  static const int ticksPerSecond = 60;
  static const int roundFrames = 60 * ticksPerSecond;
  static const int introFrames = 60;
  static const int roundOverFrames = 120;
  static const int winsNeeded = 2;
  static const int maxRounds = 5;
  static const int bufferWindow = 6;

  final FighterState p1;
  final FighterState p2;

  /// The optional teammate who joins this duel after winning the other duel.
  FighterState? ally;
  int allySide = -1;
  InputSource? allyInput;

  /// Endless extra opponents (wave 2+ and boss minions). Empty in a 1v1.
  /// [extraInputs] drives them, index-matched (null = stands idle).
  final List<FighterState> extras = [];
  final List<InputSource?> extraInputs = [];

  InputSource? input1;
  // PvP hook: in the multiplayer PR, input2 becomes a RemoteInput fed by the lockstep buffer.
  InputSource? input2;
  final int seed;
  final String mode;

  /// True in endless mode ('endless'): no rounds, no round timer.
  bool get endlessMode => mode == 'endless';

  /// Every fighter in this engine, main fighters first, then ally and extras.
  List<FighterState> get combatants => [
    p1,
    p2,
    if (ally != null) ally!,
    ...extras,
  ];

  /// Which team [f] fights for. Endless extras are on side 1.
  int sideOf(FighterState f) => f == p1 ? 0 : f == p2 ? 1 : f == ally ? allySide : 1;

  /// Hit-effect slot: 0/1 for main fighters, 2 for the ally, 3+ for extras.
  int fxSide(FighterState f) => f == ally ? 2 : combatantIndex(f);

  /// Fighters on a team, including the optional ally.
  List<FighterState> fightersOn(int side) =>
      combatants.where((f) => sideOf(f) == side).toList();

  FighterState? get loneFighter => ally == null ? null : fighter(1 - allySide);

  double sideHpFraction(int side) =>
      fightersOn(side).fold(0.0, (sum, f) => sum + f.hpFraction);

  /// The fighters opposing P1 (P2 plus extras), or both members of side 1.
  List<FighterState> get enemies =>
      combatants.where((f) => f != p1 && sideOf(f) != sideOf(p1)).toList();

  /// Combatant by index: 0 is P1, 1 is P2, 2+ are the extras.
  FighterState fighterAt(int index) =>
      index == 0 ? p1 : index == 1 ? p2 : extras[index - 2];

  /// The combatant index of [f] (0/1 for the main two, 2+ for extras).
  int combatantIndex(FighterState f) =>
      f == p1 ? 0 : f == p2 ? 1 : 2 + extras.indexOf(f);

  /// Enemies still standing.
  int get enemiesAlive => enemies.where((f) => !f.isKo).length;

  /// Enemies beaten so far this wave.
  int get enemiesKo => enemies.where((f) => f.isKo).length;

  /// True once every enemy in the wave is KO'd (endless mode only).
  bool waveCleared = false;

  /// True when P2 is the Ophiuchus boss (a boss wave).
  bool get hasBoss => p2.def.isBoss;

  /// Ground items in this endless wave (empty outside endless mode).
  final List<EndlessItem> items = [];

  /// Ticks since the last time-triggered item spawn.
  int _itemTimer = 0;

  /// Opponents beaten before this wave (set by the driver at wave start):
  /// the every-5th-kill item trigger counts across the whole run, not one wave.
  int endlessKillBase = 0;

  /// The total kill count the last kill-triggered item spawned at.
  int _killMilestone = 0;

  /// Seeded item randomness (spawn kind, position, buff durations).
  late final Random _itemRng;

  int frame = 0;
  MatchPhase phase = MatchPhase.intro;
  int phaseFrames = 0;
  int round = 1;
  int roundFramesLeft = roundFrames;
  final List<int> wins = [0, 0];
  final List<RoundResult> results = [];
  final List<Projectile> projectiles = [];
  final List<WhirlpoolZone> zones = [];

  final List<MatchEvent> _events = [];
  final List<HitFx> fx = [];

  /// 0, 1, or null for a draw. Set when [phase] is matchOver.
  int? matchWinner;

  late final MatchSnapshot snapshot = MatchSnapshot(this);

  MatchEngine({
    required FighterDef p1,
    required FighterDef p2,
    this.input1,
    this.input2,
    this.seed = 0,
    this.mode = 'quick',
  }) : p1 = FighterState(p1, x: startX1, facingRight: true),
       p2 = FighterState(p2, x: startX2, facingRight: false) {
    _itemRng = Random(seed ^ 0xE7715);
    _events.add(
      MatchEvent('FIGHTER_MATCH_START', {
        'mode': mode,
        'p1_sign': p1.sign,
        'p1_source': p1.source,
        'p2_sign': p2.sign,
        'p2_source': p2.source,
        'seed': seed,
      }),
    );
  }

  bool get isOver => phase == MatchPhase.matchOver;
  FighterState fighter(int side) => side == 0 ? p1 : p2;

  /// Adds a teammate carrying the health remaining from the other duel.
  void joinAlly(
    FighterDef def, {
    required int side,
    required int hp,
    InputSource? input,
  }) {
    if (ally != null) throw StateError('This duel already has an ally.');
    if (side != 0 && side != 1) throw ArgumentError('side must be 0 or 1');
    ally = FighterState(
      def,
      x: side == 0 ? minX + 40 : maxX - 40,
      facingRight: side == 0,
    );
    ally!.hp = hp.clamp(0, ally!.maxHp);
    allySide = side;
    allyInput = input;
  }

  /// Adds an Endless extra opponent mid-fight or before it starts (wave 2+
  /// opponents, boss minions). [hpScale]/[damageScale] are the wave's
  /// scaling (1.0 early, rising after wave 3). [x] is the spawn position;
  /// without it the extra steps in beside P2. [input] drives them (null =
  /// stands idle).
  void addExtra(
    FighterDef def, {
    double hpScale = 1.0,
    double damageScale = 1.0,
    InputSource? input,
    double? x,
  }) {
    final spawnX = x ?? (maxX - 90 - 40.0 * extras.length);
    final state = FighterState(
      def,
      x: spawnX.clamp(minX, maxX),
      facingRight: false,
    );
    state.hpScale = hpScale;
    state.damageScale = damageScale;
    state.hp = state.maxHp;
    extras.add(state);
    extraInputs.add(input);
  }

  /// The nearest living enemy to [a] (P1's target), or null when none stands.
  FighterState? _nearestEnemy(FighterState a) {
    FighterState? best;
    var bestDx = double.infinity;
    for (final e in enemies) {
      if (e.isKo) continue;
      final dx = (e.x - a.x).abs();
      if (dx < bestDx) {
        bestDx = dx;
        best = e;
      }
    }
    return best;
  }

  /// Events since the last call (the UI signs them with omniNode.dispatchEvent).
  List<MatchEvent> drainEvents() {
    final out = List<MatchEvent>.from(_events);
    _events.clear();
    return out;
  }

  /// One 60 Hz step, polling all input sources.
  void tick() {
    final a = input1?.poll(snapshot) ?? FighterIntent.none;
    final b = input2?.poll(snapshot) ?? FighterIntent.none;
    final allyIntent = ally == null
        ? FighterIntent.none
        : allyInput?.poll(snapshot) ?? FighterIntent.none;
    final extraIntents = [
      for (var i = 0; i < extras.length; i++)
        extraInputs[i]?.poll(snapshot) ?? FighterIntent.none,
    ];
    tickWith(a, b, [allyIntent, ...extraIntents]);
  }

  /// One 60 Hz step with explicit intents (tests, replays, lockstep).
  /// [extraIntents] drives the Endless extras, index-matched; ignored
  /// when there are none.
  void tickWith(
    FighterIntent a,
    FighterIntent b, [
    Object extraIntents = const <FighterIntent>[],
  ]) {
    // The third argument historically was the ally intent; endless mode uses
    // a list for its extra opponents. Accept both for source compatibility.
    final allyIntent = extraIntents is FighterIntent
        ? extraIntents
        : extraIntents is List<FighterIntent> && extraIntents.isNotEmpty
            ? extraIntents.first
            : FighterIntent.none;
    final extrasInput = extraIntents is List<FighterIntent>
        ? (extraIntents.length > 1 ? extraIntents.sublist(1) : const <FighterIntent>[])
        : const <FighterIntent>[];
    fx.clear();
    if (phase == MatchPhase.matchOver) return;
    frame++;
    switch (phase) {
      case MatchPhase.intro:
        phaseFrames++;
        p1.prevBits = a.bits;
        p2.prevBits = b.bits;
        if (ally != null) ally!.prevBits = allyIntent.bits;
        for (var i = 0; i < extras.length; i++) {
          extras[i].prevBits = i < extrasInput.length
              ? extrasInput[i].bits
              : 0;
        }
        if (phaseFrames >= introFrames) {
          phase = MatchPhase.fight;
          phaseFrames = 0;
        }
        return;
      case MatchPhase.roundOver:
        phaseFrames++;
        for (final f in combatants) {
          _physics(f);
        }
        if (phaseFrames >= roundOverFrames) _afterRound();
        return;
      case MatchPhase.matchOver:
        return;
      case MatchPhase.fight:
        break;
    }

    for (final f in combatants) {
      f.stunEndedTick = false;
      if (f.bulwarkFrames > 0) f.bulwarkFrames--;
      if (f.fistFrames > 0) f.fistFrames--;
      if (f.shieldFrames > 0) f.shieldFrames--;
    }
    // Endless waves have no round timer: the wave ends on KO, not on time.
    if (!endlessMode) roundFramesLeft--;
    final nearest = _nearestEnemy(p1);
    if (ally == null) {
      _face(p1, nearest ?? p2);
      for (final e in enemies) {
        _face(e, p1);
      }
      _act(p1, a, nearest ?? p2);
      _act(p2, b, p1);
      for (var i = 0; i < extras.length; i++) {
        _act(extras[i], i < extrasInput.length ? extrasInput[i] : FighterIntent.none, p1);
      }
    } else {
      final al = ally!;
      final lone = loneFighter!;
      final partner = fighter(allySide);
      final loneIntent = allySide == 0 ? b : a;
      final partnerIntent = allySide == 0 ? a : b;
      final target = (al.x - lone.x).abs() < (partner.x - lone.x).abs() ? al : partner;
      _face(al, lone);
      _face(lone, target);
      _act(partner, partnerIntent, lone);
      _act(lone, loneIntent, target);
      _act(al, allyIntent, lone);
    }
    for (final f in combatants) {
      _physics(f);
    }
    _separate();
    _moveProjectiles();
    _tickZones();

    // Collect both sides' hits against the same positions, then apply (so hits can trade).
    // In a 2v1 the ally also strikes the lone fighter, and the lone fighter strikes the ally.
    final hitPartner = ally == null ? p1 : fighter(allySide);
    final hitLone = ally == null ? p2 : loneFighter!;
    final hits = <_Hit>[
      if (ally == null) ...[
        if (nearest != null) ..._meleeHitsFor(p1, nearest),
        ..._meleeHitsFor(p2, p1),
        for (final e in extras) ..._meleeHitsFor(e, p1),
      ] else ...[
        ..._meleeHitsFor(hitPartner, hitLone),
        ..._meleeHitsFor(hitLone, hitPartner),
        ..._meleeHitsFor(hitLone, ally!),
        ..._meleeHitsFor(ally!, hitLone),
      ],
      ..._projectileHits(),
    ];
    for (final h in hits) {
      _apply(h);
    }
    _resolveThrows();
    // A combo ends when its defender is no longer reeling (the bonus banks).
    for (final f in combatants) {
      final d = f == p1 ? (_nearestEnemy(p1) ?? p2) : p1;
      if (f.combo > 0 && d.action != FighterAction.hitstun && !d.isKo) {
        _endCombo(f);
      }
    }
    _endlessItemsTick();
    _checkRoundEnd();
  }

  // ---------------------------------------------------------------- per-fighter logic

  void _face(FighterState f, FighterState o) {
    if (f.isAttacking ||
        f.action == FighterAction.hitstun ||
        f.isKo ||
        !f.grounded) {
      return;
  }
    if (f.x != o.x) f.facingRight = o.x > f.x;
  }

  MoveData _moveOf(FighterState f) {
    switch (f.action) {
      case FighterAction.hp:
        return f.finisher == 'one_two' ? Moves.hpOneTwo : Moves.hp;
      case FighterAction.lp:
        return Moves.lp;
      case FighterAction.hk:
        return f.finisher == 'plaza' ? Moves.hkPlaza : Moves.hk;
      case FighterAction.lk:
        return Moves.lk;
      case FighterAction.throwing:
        return Moves.throwMove;
      case FighterAction.special:
        return Specials.byId(f.activeSpecial).move;
      default:
        return Moves.hp;
    }
  }

  /// The intent bit that starts [a] (attacks only).
  int _intentOf(FighterAction a) {
    switch (a) {
      case FighterAction.hp:
        return FighterIntent.hp;
      case FighterAction.lp:
        return FighterIntent.lp;
      case FighterAction.hk:
        return FighterIntent.hk;
      case FighterAction.lk:
        return FighterIntent.lk;
      default:
        return 0;
    }
  }

  /// Ends [a]'s running combo: banks the score bonus (+50 per hit past the
  /// first) and clears the counter and the LP tail.
  void _endCombo(FighterState a) {
    if (a.combo > 1) {
      a.comboScore += (a.combo - 1) * Moves.comboBonusPerHit;
    }
    a.combo = 0;
    a.comboLpTail = 0;
  }

  /// The named-string mark for an attack started right now: after two
  /// connected LPs, HP is the One-Two (+3 damage) and HK is the Plaza
  /// Finisher (faster, harder). Anything else is unmarked.
  String _armFinisher(FighterState f, FighterAction a) {
    if (f.comboLpTail < 2) return '';
    if (a == FighterAction.hp) return 'one_two';
    if (a == FighterAction.hk) return 'plaza';
    return '';
  }

  void _start(FighterState f, FighterAction a) {
    f.action = a;
    f.actionFrames = 0;
    f.moveHits = 0;
    f.lastHitFrame = -100;
    f.bufBits = 0;
    f.bufFrames = 0;
  }

  void _act(FighterState f, FighterIntent intent, FighterState o) {
    final bits = intent.bits;
    final pressed = bits & ~f.prevBits;
    f.prevBits = bits;
    _trackCombo(f, pressed);
    if (pressed & FighterIntent.throwBtn != 0) f.lastThrowPressFrame = frame;
    const bufferable =
        FighterIntent.hp |
        FighterIntent.lp |
        FighterIntent.hk |
        FighterIntent.lk |
        FighterIntent.special |
        FighterIntent.throwBtn |
        FighterIntent.up;
    if (pressed & bufferable != 0) {
      f.bufBits = pressed & bufferable;
      f.bufFrames = bufferWindow;
    } else if (f.bufFrames > 0) {
      f.bufFrames--;
      if (f.bufFrames == 0) f.bufBits = 0;
    }
    final want = pressed | f.bufBits;
    bool wants(int flag) => want & flag != 0;
    final holdBlock = intent.has(FighterIntent.block);
    // Crouch is a held stance, available whenever the fighter is grounded and free
    // (idle/walk) or guarding (stance can switch mid-block). It pairs with block for
    // the low block and reads as "down" for directional specials (S4).
    final canCrouch =
        f.grounded &&
        (f.action == FighterAction.idle ||
            f.action == FighterAction.walk ||
            f.action == FighterAction.block);
    f.crouching = canCrouch && intent.has(FighterIntent.crouch);

    switch (f.action) {
      case FighterAction.ko:
        return;
      case FighterAction.hitstun:
        if (f.stunFrames > 0) f.stunFrames--;
        if (f.stunFrames <= 0) {
          f.stunEndedTick = true;
          f.action = f.grounded ? FighterAction.idle : FighterAction.jump;
          f.actionFrames = f.grounded ? 0 : Moves.jumpStartup;
        }
        return;
      case FighterAction.hp:
      case FighterAction.lp:
      case FighterAction.hk:
      case FighterAction.lk:
      case FighterAction.throwing:
      case FighterAction.special:
        f.actionFrames++;
        final m = _moveOf(f);
        if (f.action == FighterAction.special) _specialStep(f, o, _moveOf(f));
        // Chain: the same button again during recovery restarts the move, up to the
        // move's chainMax in a row (LP 3, HP 2; ground only).
        if (m.chainMax > 0 &&
            !f.airAttack &&
            m.isRecoveryAt(f.actionFrames) &&
            wants(_intentOf(f.action)) &&
            f.chain < m.chainMax) {
          f.chain++;
          f.finisher = '';
          _start(f, f.action);
          return;
        }
        // String cancel (S3): LP/HP recovery cancels into a different attack
        // button — the string vocabulary (LP-LP-HP, LP-LP-HK). The finisher
        // mark is armed from the combo tail at the cancel.
        if (!f.airAttack &&
            (f.action == FighterAction.lp || f.action == FighterAction.hp) &&
            m.isRecoveryAt(f.actionFrames)) {
          for (final a in const [
            FighterAction.hk,
            FighterAction.hp,
            FighterAction.lk,
            FighterAction.lp,
          ]) {
            if (a != f.action && wants(_intentOf(a))) {
              f.finisher = _armFinisher(f, a);
              f.chain = 1;
              _start(f, a);
              return;
            }
          }
        }
        // Elemental Finish (S3): a special cancelled out of an attack's
        // recovery at combo 3+ is the finisher — presentation only.
        if (!f.airAttack &&
            m.isRecoveryAt(f.actionFrames) &&
            f.combo >= 3 &&
            wants(FighterIntent.special) &&
            f.meter >= Moves.meterMax) {
          _startSpecial(f, intent);
          return;
        }
        if (f.actionFrames >= m.total) {
          f.chain = 0;
          f.finisher = '';
          f.activeSpecial = '';
          if (f.airAttack && !f.grounded) {
            f.airAttack = false;
            f.action = FighterAction.jump;
            f.actionFrames = Moves.jumpStartup;
          } else {
            f.airAttack = false;
            f.action = FighterAction.idle;
            f.actionFrames = 0;
          }
        }
        return;
      case FighterAction.block:
        f.actionFrames++;
        if (f.lag > 0) {
          // Dropping the block: recovery frames before anything else.
          f.lag--;
          if (f.lag == 0) {
            f.action = FighterAction.idle;
            f.actionFrames = 0;
          }
          return;
        }
        if (holdBlock) {
          if (f.actionFrames >= Moves.blockStartup) f.blocking = true;
          return;
        }
        if (f.blocking) {
          f.blocking = false;
          f.lag = f.def.stats.blockRecovery;
          return;
        }
        f.action = FighterAction.idle;
        f.actionFrames = 0;
        return;
      case FighterAction.jump:
        f.actionFrames++;
        if (f.grounded && f.vy == 0 && f.actionFrames == Moves.jumpStartup) {
          f.vy = f.def.stats.jumpVelocity;
          f.vx = intent.dir * f.def.stats.walkSpeed;
          f.y = 0.01;
          return;
        }
        if (!f.grounded) {
          for (final a in const [
            FighterAction.hk,
            FighterAction.hp,
            FighterAction.lk,
            FighterAction.lp,
          ]) {
            if (wants(_intentOf(a))) {
              f.airAttack = true;
              f.chain = 1;
              f.finisher = '';
              _start(f, a);
              break;
            }
          }
        }
        return;
      case FighterAction.idle:
      case FighterAction.walk:
        if (f.lag > 0) {
          f.lag--;
          f.action = FighterAction.idle;
          return;
        }
        if (wants(FighterIntent.special) &&
            f.meter >= Moves.meterMax &&
            f.grounded) {
          _startSpecial(f, intent);
          return;
        }
        if (wants(FighterIntent.throwBtn) && f.grounded) {
          f.chain = 0;
          f.airAttack = false;
          f.finisher = '';
          _start(f, FighterAction.throwing);
          return;
        }
        if (f.grounded) {
          // Attack priority when several land on one tick: HK, HP, LK, LP.
          for (final a in const [
            FighterAction.hk,
            FighterAction.hp,
            FighterAction.lk,
            FighterAction.lp,
          ]) {
            if (wants(_intentOf(a))) {
              f.chain = 1;
              f.airAttack = false;
              f.finisher = _armFinisher(f, a);
              _start(f, a);
              return;
            }
          }
        }
        if (holdBlock && f.grounded) {
          _start(f, FighterAction.block);
          return;
        }
        if (wants(FighterIntent.up) && f.grounded && !f.crouching) {
          _start(f, FighterAction.jump);
          return;
        }
        final d = intent.dir;
        if (d != 0 && f.grounded && !f.crouching) {
          f.x = _clampX(f.x + d * f.def.stats.walkSpeed);
          f.action = FighterAction.walk;
          f.actionFrames++;
        } else {
          f.action = FighterAction.idle;
          f.actionFrames = 0;
        }
        return;
    }
  }

  /// The direction held with a special press, relative to the fighter's
  /// facing: crouch = 'down', toward the opponent = 'forward', away = 'back'.
  String _specialDir(FighterState f, FighterIntent intent) {
    if (intent.has(FighterIntent.crouch)) return 'down';
    final fwd = f.facingRight ? FighterIntent.right : FighterIntent.left;
    final back = f.facingRight ? FighterIntent.left : FighterIntent.right;
    if (intent.has(fwd)) return 'forward';
    if (intent.has(back)) return 'back';
    return 'neutral';
  }

  /// The direction [pressed] just started, relative to [f]'s facing:
  /// 'forward', 'back', 'down', 'up', or '' when no direction was pressed.
  String _pressedDir(FighterState f, int pressed) {
    final fwd = f.facingRight ? FighterIntent.right : FighterIntent.left;
    final back = f.facingRight ? FighterIntent.left : FighterIntent.right;
    if (pressed & FighterIntent.crouch != 0) return 'down';
    if (pressed & fwd != 0) return 'forward';
    if (pressed & back != 0) return 'back';
    if (pressed & FighterIntent.up != 0) return 'up';
    return '';
  }

  /// The projectile special combo (Dec 5, 2026, game-wide): direction, then
  /// LP, HP, LK in that order, at most 1 s between presses. The direction
  /// is this fighter's assigned one ([ComboSpecial.directionFor]). A wrong
  /// attack button out of order, or a gap over the window, resets the
  /// sequence. Completing it with at least 25% meter fires the blast.
  void _trackCombo(FighterState f, int pressed) {
    if (f.isKo) return;
    if (f.comboStage > 0 &&
        frame - f.comboFrame > ComboSpecial.windowFrames) {
      f.comboStage = 0;
    }
    if (f.comboStage == 0) {
      if (_pressedDir(f, pressed) == ComboSpecial.directionFor(f.def.sign)) {
        f.comboStage = 1;
        f.comboFrame = frame;
      }
      return;
    }
    final want = switch (f.comboStage) {
      1 => FighterIntent.lp,
      2 => FighterIntent.hp,
      _ => FighterIntent.lk,
    };
    if (pressed & want != 0) {
      f.comboFrame = frame;
      if (f.comboStage == 3) {
        f.comboStage = 0;
        _fireCombo(f);
      } else {
        f.comboStage++;
      }
      return;
    }
    // A different attack button out of order breaks the sequence. Movement
    // directions do not: walking between presses is normal play.
    if (pressed &
            (FighterIntent.lp |
                FighterIntent.hp |
                FighterIntent.lk |
                FighterIntent.hk) !=
        0) {
      f.comboStage = 0;
    }
  }

  void _fireCombo(FighterState f) {
    if (f.meter < ComboSpecial.meterCost) return;
    f.meter -= ComboSpecial.meterCost;
    f.specialsUsed++;
    projectiles.add(
      Projectile(
        owner: combatantIndex(f),
        specialId: ComboSpecial.blastId,
        x: f.x + (f.facingRight ? 30 : -30),
        y: 30,
        dir: f.facingRight ? 1 : -1,
        speed: ComboSpecial.blast.projectileSpeed,
        life: ComboSpecial.blast.projectileLife,
      ),
    );
    _events.add(
      MatchEvent('FIGHTER_COMBO_BLAST', {
        'mode': mode,
        'sign': f.def.sign,
        'meter': f.meter,
      }),
    );
  }

  /// Endless items (mode 'endless' only): a time trigger every 30 s and a
  /// kill trigger every 5th opponent KO'd, each spawning a random item;
  /// walk-over pickup within range while grounded.
  void _endlessItemsTick() {
    if (!endlessMode || phase != MatchPhase.fight) return;
    _itemTimer++;
    if (_itemTimer >= EndlessTuning.timeSpawnFrames) {
      _itemTimer = 0;
      _spawnItem();
    }
    final kills = endlessKillBase + enemiesKo;
    if (kills > 0 &&
        kills % EndlessTuning.killSpawnEvery == 0 &&
        kills != _killMilestone) {
      _killMilestone = kills;
      _spawnItem();
    }
    if (p1.isKo || !p1.grounded) return;
    for (final item in List.of(items)) {
      if ((p1.x - item.x).abs() <= EndlessTuning.pickupRange) {
        _applyItem(item);
        items.remove(item);
      }
    }
  }

  void _spawnItem() {
    final kind = EndlessItemKind.values[_itemRng.nextInt(
      EndlessItemKind.values.length,
    )];
    final x = minX + 40 + _itemRng.nextDouble() * (maxX - minX - 80);
    items.add(EndlessItem(kind: kind, x: x));
  }

  /// Applies a picked-up item to P1. Hearts heal at once; fist and shield
  /// run for a random 8–16 s (their durations vary per pickup, Dec 5).
  void _applyItem(EndlessItem item) {
    switch (item.kind) {
      case EndlessItemKind.smallHeart:
        p1.hp = _ci(p1.hp + EndlessTuning.smallHeartHeal, 0, p1.maxHp);
      case EndlessItemKind.bigHeart:
        p1.hp = _ci(p1.hp + EndlessTuning.bigHeartHeal, 0, p1.maxHp);
      case EndlessItemKind.fist:
        p1.fistFrames =
            EndlessTuning.buffMinFrames +
            _itemRng.nextInt(
              EndlessTuning.buffMaxFrames - EndlessTuning.buffMinFrames,
            );
      case EndlessItemKind.shield:
        p1.shieldFrames =
            EndlessTuning.buffMinFrames +
            _itemRng.nextInt(
              EndlessTuning.buffMaxFrames - EndlessTuning.buffMinFrames,
            );
    }
    _events.add(
      MatchEvent('FIGHTER_ITEM_PICKUP', {
        'mode': mode,
        'kind': item.kind.name,
      }),
    );
  }

  void _startSpecial(FighterState f, FighterIntent intent) {
    f.meter -= Moves.meterMax;
    f.specialsUsed++;
    final SpecialDef s;
    if (f.def.isBoss) {
      // The boss cycles elements AND directions — all sixteen.
      s = Specials.bossCycle[f.specialCursor % Specials.bossCycle.length];
      f.specialCursor++;
    } else {
      s = Specials.directional(f.def.element, _specialDir(f, intent));
    }
    if (s.kind == SpecialKind.teleportEscape) {
      // Slipstream refunds 20 (net cost 80).
      f.meter = _ci(f.meter + 20, 0, Moves.meterMax);
    }
    f.activeSpecial = s.id;
    f.chain = 0;
    // A special started at combo 3+ is an Elemental Finish (presentation only).
    f.finisher = f.combo >= 3 ? 'elemental' : '';
    _start(f, FighterAction.special);
  }

  void _teleportBeside(FighterState f, FighterState o, {required bool front}) {
    final dirSign = o.facingRight ? 1 : -1; // the opponent's facing
    final spot = front ? o.x + dirSign * 55 : o.x - dirSign * 55;
    f.x = _clampX(spot);
    f.facingRight = o.x > f.x;
  }

  void _specialStep(FighterState f, FighterState o, MoveData m) {
    final s = Specials.byId(f.activeSpecial);
    final side = sideOf(f);
    final fromAlly = f == ally;
    switch (s.kind) {
      case SpecialKind.dashMultiHit:
        // Flare Rush / Landslide: dash toward the opponent over the active
        // frames, stopping at striking distance (the hits land via _meleeHits).
        if (m.isActiveAt(f.actionFrames) && f.grounded) {
          final dir = f.facingRight ? 1.0 : -1.0;
          var nx = f.x + dir * s.dashDistance / m.active;
          final stop = o.x - dir * (minSpacing + 4);
          nx = dir > 0 ? (nx > stop ? stop : nx) : (nx < stop ? stop : nx);
          f.x = _clampX(nx);
        }
      case SpecialKind.teleportHeavy:
        // Gale Step: at the end of startup, appear behind the opponent.
        if (f.actionFrames == m.startup) {
          final behind = o.facingRight ? o.x - 48 : o.x + 48;
          f.x = _clampX(behind);
          f.facingRight = o.x > f.x;
        }
      case SpecialKind.projectilePull:
      case SpecialKind.groundCrack:
        // Undertow / Riptide / Ebb / Fissure: spawn the projectile as the
        // active frames begin (one projectile in flight at a time, as today).
        if (f.actionFrames == m.startup && projectiles.isEmpty) {
          projectiles.add(
            Projectile(
              owner: side,
              fromAlly: fromAlly,
              specialId: s.id,
              x: f.x + (f.facingRight ? 30 : -30),
              // The crack's draw offset puts it on the ground line.
              y: s.kind == SpecialKind.groundCrack ? -34 : 30,
              dir: f.facingRight ? 1 : -1,
              speed: s.projectileSpeed,
              life: s.projectileLife,
            ),
          );
        }
      case SpecialKind.dashBackBurst:
        // Backdraft: the burst is left at the start point on frame 1; the
        // caster retreats 120 px over the startup+active window.
        if (f.actionFrames == 1 && projectiles.isEmpty) {
          projectiles.add(
            Projectile(
              owner: side,
              fromAlly: fromAlly,
              specialId: s.id,
              x: f.x,
              y: 30,
              dir: f.facingRight ? 1 : -1,
              speed: 0,
              life: s.projectileLife,
            ),
          );
        }
        if (f.actionFrames <= m.startup + m.active) {
          f.x = _clampX(f.x - (f.facingRight ? 6 : -6));
        }
      case SpecialKind.leapStrike:
        // Blaze Arc: launch on frame 1; gravity flies the arc, the strike
        // itself resolves through _meleeHits as an overhead.
        if (f.actionFrames == 1) {
          f.vy = 8.5;
          f.vx = f.facingRight ? 3.0 : -3.0;
        }
      case SpecialKind.bulwark:
        if (f.actionFrames == 1) f.bulwarkFrames = 30;
      case SpecialKind.teleportStrike2:
        // Crosswind: strike in front at startup's end, then — once the first
        // hit has landed and the spacing has passed — again from behind.
        if (f.actionFrames == m.startup) {
          _teleportBeside(f, o, front: true);
        }
        if (f.moveHits == 1 &&
            f.actionFrames == f.lastHitFrame + s.hitSpacing) {
          _teleportBeside(f, o, front: false);
        }
      case SpecialKind.teleportEscape:
        // Slipstream: at startup's end, appear at max range from the opponent.
        if (f.actionFrames == m.startup) {
          f.x = o.x <= arenaWidth / 2 ? maxX : minX;
          f.facingRight = o.x > f.x;
        }
      case SpecialKind.teleportDrop:
        // Downburst: at startup's end, appear above the opponent and drop;
        // the strike resolves through _meleeHits as an overhead.
        if (f.actionFrames == m.startup) {
          f.x = _clampX(o.x);
          f.y = 55;
          f.vy = -3;
          f.vx = 0;
          f.facingRight = !o.facingRight;
        }
      case SpecialKind.zone:
        // Whirlpool: the zone opens at the caster's feet as active begins.
        if (f.actionFrames == m.startup) {
          zones.add(
            WhirlpoolZone(
              owner: side,
              fromAlly: fromAlly,
              x: f.x,
              framesLeft: 30,
            ),
          );
        }
      case SpecialKind.shockwave:
        break; // Quake Stomp / Scorch Fan: the hit itself is the whole effect.
    }
  }

  void _physics(FighterState f) {
    if (f.y > 0 || f.vy > 0) {
      f.y += f.vy;
      f.vy -= gravity;
      f.x = _clampX(f.x + f.vx);
      if (f.y <= 0) {
        f.y = 0;
        f.vy = 0;
        f.vx = 0;
        if (f.action == FighterAction.jump) {
          f.action = FighterAction.idle;
          f.actionFrames = 0;
          f.lag = Moves.jumpLanding;
        } else if (f.airAttack && f.isAttacking) {
          f.action = FighterAction.idle;
          f.actionFrames = 0;
          f.airAttack = false;
          f.chain = 0;
          f.lag = Moves.jumpLanding;
        }
      }
    }
  }

  void _separate() {
    final all = combatants;
    for (var i = 0; i < all.length; i++) {
      for (var j = i + 1; j < all.length; j++) {
        _separatePair(all[i], all[j]);
      }
    }
  }

  void _separatePair(FighterState a, FighterState b) {
    final dx = b.x - a.x;
    if (dx.abs() >= minSpacing || (a.y - b.y).abs() > 60) return;
    final aLeft = dx > 0 || (dx == 0 && a.facingRight);
    final overlap = (minSpacing - dx.abs()) / 2;
    final l = aLeft ? a : b;
    final r = aLeft ? b : a;
    l.x -= overlap;
    r.x += overlap;
    if (l.x < minX) {
      r.x += minX - l.x;
      l.x = minX;
    }
    if (r.x > maxX) {
      l.x -= r.x - maxX;
      r.x = maxX;
    }
  }

  void _moveProjectiles() {
    for (final p in projectiles) {
      p.x += p.dir * p.speed;
      p.life--;
    }
    projectiles.removeWhere((p) => p.life <= 0 || p.x < 0 || p.x > arenaWidth);
  }

  /// Whirlpool zones (S4): drag a grounded opponent inside the radius toward
  /// the centre at 3 px/tick; on expiry, burst for the move's damage if the
  /// opponent is still inside. In a 2v1 a zone drags and bursts every enemy
  /// fighter in range, not just the main one.
  void _tickZones() {
    if (zones.isEmpty) return;
    for (final z in List.of(zones)) {
      final a = z.fromAlly && ally != null ? ally! : fighter(z.owner);
      final defenders = fightersOn(1 - z.owner);
      for (final d in defenders) {
        if (!d.isKo && d.grounded && (d.x - z.x).abs() <= 50) {
          final delta = z.x - d.x;
          d.x = _clampX(
            d.x + (delta.abs() <= 3 ? delta : (delta > 0 ? 3.0 : -3.0)),
          );
        }
      }
      z.framesLeft--;
      if (z.framesLeft <= 0) {
        zones.remove(z);
        const s = Specials.whirlpool;
        for (final d in defenders) {
          if (!d.isKo && (d.x - z.x).abs() <= 50) {
            _apply(
              _Hit(
                attacker: z.owner,
                a: a,
                d: d,
                move: s.move,
                dir: d.x >= z.x ? 1 : -1,
                originX: z.x,
                special: true,
                melee: false,
                guardWeight: s.move.guardWeight,
              ),
            );
          }
        }
      }
    }
  }

  static int _ci(int v, int lo, int hi) => v < lo ? lo : (v > hi ? hi : v);

  double _clampX(double x) => x < minX ? minX : (x > maxX ? maxX : x);

  // ---------------------------------------------------------------- hits

  /// One attacker's melee hit against [d] (their nearest enemy, or P1 for
  /// an enemy attacker). Unchanged for a 1v1: P1 vs P2 and P2 vs P1.
  List<_Hit> _meleeHitsFor(FighterState a, FighterState d) {
    // Throws never strike: they resolve in _resolveThrows, after strikes.
    if (a.action == FighterAction.throwing) return const [];
    if (!a.isAttacking || d.isKo) return const [];
    final m = _moveOf(a);
    final activeDef = a.action == FighterAction.special
        ? Specials.byId(a.activeSpecial)
        : null;
    // Specials that hit through other channels (projectiles, zones, pure
    // movement or defence) never strike through the melee path.
    if (activeDef != null &&
        (activeDef.kind == SpecialKind.projectilePull ||
            activeDef.kind == SpecialKind.groundCrack ||
            activeDef.kind == SpecialKind.dashBackBurst ||
            activeDef.kind == SpecialKind.bulwark ||
            activeDef.kind == SpecialKind.teleportEscape ||
            activeDef.kind == SpecialKind.zone)) {
      return const [];
    }
    // The multi-hit fix: one hit per move use, except multi-hit specials
    // (Flare Rush 3, Crosswind 2), hitSpacing frames apart.
    if (a.moveHits >= m.maxHits) return const [];
    final spacing = activeDef?.hitSpacing ?? Specials.flareRushHitSpacing;
    if (m.maxHits > 1 && a.actionFrames - a.lastHitFrame < spacing) {
      return const [];
  }
    // Once a multi-hit move connects, its follow-ups keep their cadence even past the active frames, so a
    // Flare Rush that makes contact late in its dash still lands all 3 hits.
    final followUp =
        m.maxHits > 1 &&
        a.moveHits > 0 &&
        a.actionFrames - a.lastHitFrame <= 2 * spacing;
    if (!m.isActiveAt(a.actionFrames) && !followUp) return const [];
    final dx = d.x - a.x;
    final inFront = a.facingRight ? dx >= -10 : dx <= 10;
    // Follow-ups reach as far as the earlier hits pushed the defender.
    final reach = m.range + (followUp ? m.knockback * a.moveHits : 0);
    if (!inFront || dx.abs() > reach) return const [];
    if (a.airAttack) {
      if ((d.y - a.y).abs() > 80 || d.y > a.y + 40) return const [];
    } else if (d.y > m.reachUp) {
      return const [];
    }
    return [
      _Hit(
        attacker: combatantIndex(a),
        a: a,
        d: d,
        move: m,
        dir: a.facingRight ? 1 : -1,
        originX: a.x,
        unblockable: a.airAttack, // an air attack hits a blocking opponent
        special: a.action == FighterAction.special,
        heavy: a.action == FighterAction.hk,
        guardWeight: m.guardWeight,
      ),
    ];
  }

  List<_Hit> _projectileHits() {
    final out = <_Hit>[];
    for (final p in projectiles) {
      if (p.life <= 0) continue;
      final s = Specials.byId(p.specialId);
      final a = fighterAt(p.owner);
      // A P1 projectile can hit any living enemy in its path; an enemy's
      // projectile only ever threatens P1.
      final defenders = p.owner == 0
          ? enemies.where((f) => !f.isKo).toList()
          : [p1];
      FighterState? hit;
      var bestDx = double.infinity;
      for (final d in defenders) {
        if (d.isKo) continue;
        // Fissure's crack runs along the ground: it whiffs airborne completely.
        final heightOk = s.kind == SpecialKind.groundCrack
            ? d.grounded
            : d.y <= s.move.reachUp;
        final dx = (p.x - d.x).abs();
        if (dx <= s.move.range && heightOk && dx < bestDx) {
          bestDx = dx;
          hit = d;
        }
      }
      final d = hit;
      if (d == null) continue;
      out.add(
        _Hit(
          attacker: p.owner,
          a: a,
          d: d,
          move: s.move,
          dir: p.dir,
          originX: p.x - p.dir * 10,
          special: true,
          pull: s.pull,
          melee: false,
          guardWeight: s.move.guardWeight,
        ),
      );
      p.life = 0;
    }
    projectiles.removeWhere((p) => p.life <= 0);
    return out;
  }

  /// Throws resolve after strikes, so the ruled counters all fall out naturally:
  /// a strike that lands during throw startup has already put the thrower in
  /// hitstun (the throw is gone), a defender already in hitstun cannot be thrown
  /// (a throw cannot be combo'd into), an airborne defender cannot be grabbed,
  /// and block does nothing — the throw is the turtle tax. A defender who pressed
  /// throw within [Moves.throwTechWindow] frames of the grab connecting (or who
  /// is throwing themselves) techs it: both reset to neutral, small pushback,
  /// no damage.
  void _resolveThrows() {
    for (final a in combatants) {
      // P1 throws the nearest enemy; every enemy throws P1.
      final initialDefender = a == p1 ? _nearestEnemy(p1) : p1;
      if (initialDefender == null) continue;
      if (a.action != FighterAction.throwing || a.moveHits > 0) continue;
      const m = Moves.throwMove;
      if (!m.isActiveAt(a.actionFrames) || !a.grounded) continue;
      FighterState? d;
      var best = double.infinity;
      for (final e in fightersOn(1 - sideOf(a))) {
        if (e.isKo || !e.grounded || e.action == FighterAction.hitstun) {
          continue;
        }
        final dx = e.x - a.x;
        final inFront = a.facingRight ? dx >= -10 : dx <= 10;
        if (!inFront || dx.abs() > m.range) continue;
        if (dx.abs() < best) {
          best = dx.abs();
          d = e;
        }
      }
      if (d == null) continue;
      a.moveHits = 1; // the grab resolves once, whichever way it goes
      final teched =
          d.action == FighterAction.throwing ||
          frame - d.lastThrowPressFrame <= Moves.throwTechWindow;
      final dir = a.facingRight ? 1 : -1;
      if (teched) {
        a.action = FighterAction.idle;
        a.actionFrames = 0;
        d.action = FighterAction.idle;
        d.actionFrames = 0;
        d.blocking = false;
        // The tech consumed the defender's throw press: clear its input
        // buffer so the same press does not launch a throw once free.
        d.bufBits = 0;
        d.bufFrames = 0;
        a.x = _clampX(a.x - dir * Moves.throwTechPushback);
        d.x = _clampX(d.x + dir * Moves.throwTechPushback);
        fx.add(
          HitFx(
            defender: combatantIndex(d),
            blocked: false,
            heavy: false,
            special: false,
            throwTech: true,
          ),
        );
        continue;
      }
      _endCombo(a); // a throw ends any running combo, either side
      _endCombo(d);
      final dmg = _damage(a, m);
      d.hp = _ci(d.hp - dmg, 0, d.maxHp);
      a.meter = _ci(a.meter + Moves.meterOnHit, 0, Moves.meterMax);
      a.hitsLanded++;
      a.damageDealt += dmg;
      d.blocking = false;
      d.lag = 0;
      d.chain = 0;
      d.airAttack = false;
      d.activeSpecial = '';
      d.bufBits = 0;
      d.bufFrames = 0;
      d.action = FighterAction.hitstun;
      d.actionFrames = 0;
      d.stunFrames = Moves.throwStun;
      d.x = _clampX(d.x + dir * m.knockback);
      if (d.hp <= 0) _ko(d);
      fx.add(
        HitFx(
          defender: combatantIndex(d),
          blocked: false,
          heavy: true,
          special: false,
          throwHit: true,
          ko: d.isKo,
        ),
      );
    }
  }

  /// Base damage for [a]'s [m]: the move's damage, the attacker's power
  /// multiplier, the Endless wave scale, and the fist buff while active.
  int _damage(FighterState a, MoveData m) => (m.damage *
          a.def.stats.damageMultiplier *
          a.damageScale *
          (a.fistFrames > 0 ? EndlessTuning.fistDamageBonus : 1.0))
      .round();

  void _apply(_Hit h) {
    final a = h.a, d = h.d;
    if (d.isKo && d.hp <= 0) return;
    if (h.melee) {
      a.moveHits++;
      a.lastHitFrame = a.actionFrames;
    }
    // Shield (Endless item): the defender takes less damage while active.
    var dmg = _damage(a, h.move);
    if (d.shieldFrames > 0) {
      dmg = (dmg * EndlessTuning.shieldDamageTaken).round();
    }
    final facesAttacker = d.facingRight == (h.originX > d.x);
    // The high/low rule: lows are blocked only crouching, overheads only standing,
    // mids either way. Wrong stance = the hit lands clean.
    final stanceOk = switch (h.move.height) {
      HitHeight.low => d.crouching,
      HitHeight.overhead => !d.crouching,
      HitHeight.mid => true,
    };
    final blocked =
        !h.unblockable &&
        stanceOk &&
        d.blocking &&
        d.grounded &&
        d.action == FighterAction.block &&
        facesAttacker;
    if (blocked) {
      _endCombo(a); // a blocked hit ends the attacker's combo
      // Bulwark (S4): reinforced guard takes no chip at all.
      final bulwarked = d.bulwarkFrames > 0;
      final chip = bulwarked ? 0 : _ci((dmg * Moves.chipFraction).round(), 1, dmg);
      d.hp = _ci(d.hp - chip, 0, d.maxHp);
      a.meter = _ci(a.meter + Moves.meterOnBlock, 0, Moves.meterMax);
      a.hitsBlocked++;
      a.damageDealt += chip;
      d.x = _clampX(d.x + h.dir * h.move.knockback / 2);
      // A multi-hit move (Flare Rush) counts as ONE blocked hit for the guard-break rule: only its
      // first blocked hit is recorded, so a fully blocked special alone never breaks the guard.
      final followUpOfSameMove =
          h.melee && h.move.maxHits > 1 && a.moveHits > 1;
      d.blockedAt.removeWhere((t) => frame - t >= Moves.guardBreakWindow);
      var broke = false;
      // Bulwark also accumulates no guard-break credit; a heavy guard weight
      // (Landslide) records its hit more than once.
      if (!bulwarked && !followUpOfSameMove) {
        for (var i = 0; i < h.guardWeight; i++) {
          d.blockedAt.add(frame);
        }
      }
      if (!bulwarked &&
          !followUpOfSameMove &&
          d.blockedAt.length >= Moves.guardBreakHits) {
        d.blockedAt.clear();
        d.blocking = false;
        d.lag = 0;
        d.action = FighterAction.hitstun;
        d.stunFrames = Moves.guardBreakStun;
        a.guardBreaks++;
        broke = true;
      }
      if (d.hp <= 0) _ko(d);
      fx.add(
        HitFx(
          defender: combatantIndex(d),
          blocked: true,
          heavy: h.heavy,
          special: h.special,
          guardBreak: broke,
          ko: d.isKo,
        ),
      );
      return;
    }
    d.hp = _ci(d.hp - dmg, 0, d.maxHp);
    a.meter = _ci(a.meter + Moves.meterOnHit, 0, Moves.meterMax);
    a.hitsLanded++;
    a.damageDealt += dmg;
    // Combo bookkeeping (S3): getting hit ends the defender's own combo. The
    // attacker's counter continues while the defender is still reeling — in
    // hitstun, or on the very tick their stun expired (they never got an
    // actionable frame) — and restarts at 1 otherwise.
    _endCombo(d);
    if (d.action == FighterAction.hitstun || d.stunEndedTick) {
      a.combo++;
    } else {
      a.combo = 1;
    }
    if (a.combo > a.bestCombo) a.bestCombo = a.combo;
    a.comboLpTail = h.move.id == 'lp' ? a.comboLpTail + 1 : 0;
    // The hit cancels whatever the defender was doing.
    d.blocking = false;
    d.lag = 0;
    d.chain = 0;
    d.airAttack = false;
    d.activeSpecial = '';
    d.bufBits = 0;
    d.bufFrames = 0;
    d.action = FighterAction.hitstun;
    d.actionFrames = 0;
    d.stunFrames = h.move.hitstun + h.move.stunBonus;
    if (h.pull > 0) {
      // Undertow pulls toward the caster, never past it.
      final toward = a.x > d.x ? 1 : -1;
      var nx = d.x + toward * h.pull;
      final limit = a.x - toward * minSpacing;
      if (toward > 0 && nx > limit) nx = limit;
      if (toward < 0 && nx < limit) nx = limit;
      d.x = _clampX(nx);
    } else {
      d.x = _clampX(d.x + h.dir * h.move.knockback);
    }
    if (d.hp <= 0) _ko(d);
    fx.add(
      HitFx(
        defender: combatantIndex(d),
        blocked: false,
        heavy: h.heavy,
        special: h.special,
        ko: d.isKo,
        elementalFinish: h.special && a.finisher == 'elemental',
      ),
    );
  }

  void _ko(FighterState f) {
    f.hp = 0;
    f.action = FighterAction.ko;
    f.blocking = false;
    f.activeSpecial = '';
  }

  // ---------------------------------------------------------------- rounds

  void _checkRoundEnd() {
    if (endlessMode) {
      // Endless waves have no rounds and no timer: the wave ends when every
      // enemy is KO'd, the run ends when the player is KO'd.
      if (p1.isKo) {
        _endCombo(p1);
        _endCombo(p2);
        for (final e in extras) {
          _endCombo(e);
        }
        phase = MatchPhase.matchOver;
        matchWinner = 1;
        projectiles.clear();
        zones.clear();
        _events.add(MatchEvent('FIGHTER_MATCH_END', summary()));
        return;
      }
      if (enemiesAlive == 0) {
        _endCombo(p1);
        _endCombo(p2);
        for (final e in extras) {
          _endCombo(e);
        }
        waveCleared = true;
        phase = MatchPhase.matchOver;
        matchWinner = 0;
        projectiles.clear();
        zones.clear();
        _events.add(
          MatchEvent('FIGHTER_WAVE_END', {
            'mode': mode,
            'wave_cleared': true,
          }),
        );
      }
      return;
    }
    final sideKo = [
      fightersOn(0).isNotEmpty && fightersOn(0).every((f) => f.hp <= 0),
      fightersOn(1).isNotEmpty && fightersOn(1).every((f) => f.hp <= 0),
    ];
    int? winner;
    bool ko;
    if (sideKo[0] || sideKo[1]) {
      ko = true;
      winner = (sideKo[0] && sideKo[1]) ? null : (sideKo[0] ? 1 : 0);
    } else if (roundFramesLeft <= 0) {
      ko = false;
      final f0 = sideHpFraction(0), f1 = sideHpFraction(1);
      winner = f0 == f1 ? null : (f0 > f1 ? 0 : 1);
    } else {
      return;
    }
    for (final f in combatants) {
      _endCombo(f); // combos end on round end; the bonuses bank
    }
    final w = winner == null ? null : fighter(winner);
    final r = RoundResult(
      round: round,
      winner: winner,
      ko: ko,
      winnerHp: w?.hp ?? 0,
      winnerMaxHp: w?.maxHp ?? 0,
      framesLeft: roundFramesLeft < 0 ? 0 : roundFramesLeft,
    );
    results.add(r);
    if (winner != null) wins[winner]++;
    projectiles.clear();
    zones.clear();
    _events.add(
      MatchEvent('FIGHTER_ROUND_END', {
        'mode': mode,
        ...r.toJson(),
        'p1_hp': p1.hp,
        'p2_hp': p2.hp,
        'wins': [wins[0], wins[1]],
      }),
    );
    phase = MatchPhase.roundOver;
    phaseFrames = 0;
  }

  bool get _decided =>
      wins[0] >= winsNeeded ||
      wins[1] >= winsNeeded ||
      results.length >= maxRounds;

  void _afterRound() {
    if (_decided) {
      phase = MatchPhase.matchOver;
      matchWinner = wins[0] == wins[1] ? null : (wins[0] > wins[1] ? 0 : 1);
      _events.add(MatchEvent('FIGHTER_MATCH_END', summary()));
      return;
    }
    round++;
    roundFramesLeft = roundFrames;
    p1.resetForRound(x: startX1, facingRight: true);
    p2.resetForRound(x: startX2, facingRight: false);
    if (ally != null) {
      ally!.resetForRound(
        x: allySide == 0 ? minX + 40 : maxX - 40,
        facingRight: allySide == 0,
      );
    }
    phase = MatchPhase.intro;
    phaseFrames = 0;
  }

  /// The match summary (the FIGHTER_MATCH_END payload). Hit counts replace per-hit events.
  Map<String, dynamic> summary() {
    Map<String, dynamic> side(FighterState f) => {
      'sign': f.def.sign,
      'source': f.def.source,
      'hits_landed': f.hitsLanded,
      'hits_blocked': f.hitsBlocked,
      'specials': f.specialsUsed,
      'guard_breaks': f.guardBreaks,
      'damage': f.damageDealt,
      'combo_score': f.comboScore,
      'best_combo': f.bestCombo,
    };
    return {
      'mode': mode,
      'winner': matchWinner == null ? 'draw' : (matchWinner == 0 ? 'p1' : 'p2'),
      'wins': [wins[0], wins[1]],
      'rounds': [for (final r in results) r.toJson()],
      'frames': frame,
      'duration_ms': frame * 1000 ~/ ticksPerSecond,
      'seed': seed,
      'p1': side(p1),
      'p2': side(p2),
      'final_state_hash': stateHash(),
    };
  }

  // ---------------------------------------------------------------- determinism

  /// Every value that affects future ticks, in a fixed order. Same seed + same inputs -> same bytes.
  Uint8List stateBytes() {
    final b = BytesBuilder(copy: false);
    final bd = ByteData(8);
    void i32(int v) {
      bd.setInt32(0, v, Endian.little);
      b.add(bd.buffer.asUint8List(0, 4).toList());
    }

    void f64(double v) {
      bd.setFloat64(0, v, Endian.little);
      b.add(bd.buffer.asUint8List(0, 8).toList());
    }

    void str(String s) {
      i32(s.length);
      for (final c in s.codeUnits) {
        i32(c);
      }
    }

    i32(frame);
    i32(phase.index);
    i32(phaseFrames);
    i32(round);
    i32(roundFramesLeft);
    i32(wins[0]);
    i32(wins[1]);
    i32(results.length);
    i32(combatants.length);
    for (final f in combatants) {
      f64(f.x);
      f64(f.y);
      f64(f.vy);
      f64(f.vx);
      i32(f.hp);
      i32(f.meter);
      i32(f.action.index);
      i32(f.actionFrames);
      i32(f.facingRight ? 1 : 0);
      i32(f.blocking ? 1 : 0);
      i32(f.crouching ? 1 : 0);
      i32(f.stunFrames);
      i32(f.chain);
      i32(f.combo);
      i32(f.comboLpTail);
      str(f.finisher);
      i32(f.comboScore);
      i32(f.bestCombo);
      i32(f.stunEndedTick ? 1 : 0);
      i32(f.moveHits);
      i32(f.lastHitFrame);
      i32(f.lag);
      i32(f.blockedAt.length);
      for (final t in f.blockedAt) {
        i32(t);
      }
      i32(f.specialCursor);
      str(f.activeSpecial);
      i32(f.airAttack ? 1 : 0);
      i32(f.prevBits);
      i32(f.bufBits);
      i32(f.bufFrames);
      i32(f.lastThrowPressFrame);
      i32(f.hitsLanded);
      i32(f.hitsBlocked);
      i32(f.specialsUsed);
      i32(f.guardBreaks);
      i32(f.damageDealt);
      i32(f.bulwarkFrames);
      f64(f.damageScale);
      f64(f.hpScale);
      i32(f.fistFrames);
      i32(f.shieldFrames);
      i32(f.comboStage);
      i32(f.comboFrame);
    }
    i32(projectiles.length);
    for (final p in projectiles) {
      i32(p.owner);
      str(p.specialId);
      f64(p.x);
      f64(p.y);
      i32(p.dir);
      f64(p.speed);
      i32(p.life);
    }
    i32(zones.length);
    for (final z in zones) {
      i32(z.owner);
      f64(z.x);
      i32(z.framesLeft);
    }
    i32(items.length);
    for (final item in items) {
      i32(item.kind.index);
      f64(item.x);
    }
    i32(_itemTimer);
    i32(_killMilestone);
    i32(waveCleared ? 1 : 0);
    return b.toBytes();
  }

  /// sha256 of [stateBytes], hex. Used for the desync check in the multiplayer PR.
  String stateHash() => sha256.convert(stateBytes()).toString();
}
