// 2v2 linked duels — the match model (spec v0.2 §1, §5, §11; Defensive
// Publication No. 5). Pure Dart: no Flutter imports, unit-testable in the
// VM (see test/team_match_test.dart).
//
// One match, two duels, four slots, two teams, two viewpoints — never two
// stitched matches. Pairings are fixed at match start and never shuffle:
// Duel A is always slot 0 vs slot 2, Duel B always slot 1 vs slot 3.
// Team 0 is slots 0 and 1; team 1 is slots 2 and 3.
//
// A duel is the first round of its [MatchEngine]: the duel ends the moment
// that engine records its first round result, and the match stops ticking
// it. Both duels share one match clock (they tick together, once per
// [tick]), so both start and time out together.
import 'package:brawler_core/game/cpu_brain.dart';
import 'package:brawler_core/game/fighter.dart';
import 'package:brawler_core/game/input.dart';
import 'package:brawler_core/game/match_engine.dart';

/// Duel A (slots 0 vs 2) or Duel B (slots 1 vs 3).
enum TeamDuel { a, b }

/// One of the four slots in a 2v2 match. Slots 0..3 are P1..P4.
class TeamSlot {
  /// 0..3. Team 0 is slots 0 and 1; team 1 is slots 2 and 3.
  final int index;
  final String name;
  final FighterDef def;

  /// True when a bot drives this slot (bot fill, or a bot takeover after
  /// a disconnect).
  bool isBot;

  /// True for the slot on this phone.
  final bool isLocal;

  TeamSlot({
    required this.index,
    required this.name,
    required this.def,
    this.isBot = false,
    this.isLocal = false,
  });

  int get team => index < 2 ? 0 : 1;

  /// The duel this slot fights in.
  TeamDuel get duel => index == 0 || index == 2 ? TeamDuel.a : TeamDuel.b;

  /// This slot's side inside its duel engine (0 = the engine's P1).
  int get duelSide => index == 0 || index == 1 ? 0 : 1;
}

/// The ruled 2v2 settings (D2/D3/D4/D5, Dec 4, 2026).
class TeamMatchConfig {
  /// Exactly four slots, P1..P4 in order.
  final List<TeamSlot> slots;

  /// 2v1 Finish (D3): OFF by default. When ON, the winner of a finished
  /// duel joins their partner's ring at the health they ended with.
  final bool twoVOneFinish;

  final int seed;

  /// Bot difficulty for fill and takeover slots (0..1).
  final double difficulty;

  const TeamMatchConfig({
    required this.slots,
    this.twoVOneFinish = false,
    this.seed = 0,
    this.difficulty = 0.5,
  });
}

/// One 2v2 match: two [MatchEngine]s, one shared clock, one team result.
class TeamMatch {
  /// Seconds of matchmaking before empty slots are filled with bots (§5).
  static const int botFillAfterSeconds = 20;

  /// Seconds a disconnected player has to rejoin before the match counts
  /// as their loss (§11).
  static const int rejoinWindowSeconds = 30;

  final TeamMatchConfig config;
  final MatchEngine duelA;
  final MatchEngine duelB;

  /// Frames ticked since the shared 3-2-1 countdown.
  int matchFrames = 0;

  /// Input source per slot. The screen binds these (touch/keyboard for the
  /// local slot, [CpuInput] for bots, lockstep for remote peers).
  final Map<int, InputSource> inputs = {};

  /// Slots currently driven by a bot takeover after a disconnect.
  final Set<int> botTakeover = {};

  /// Match frame at which each slot disconnected (for the rejoin window).
  final Map<int, int> disconnectedAt = {};

  /// Slots that forfeited by staying away past the rejoin window.
  final Set<int> forfeited = {};

  /// True once a 2v1 join has happened (at most one per match).
  bool twoVOneJoined = false;

  /// The slot that joined as the 2v1 ally, or null when no join happened.
  int? twoVOneJoinerSlot;

  TeamMatch(this.config)
    : duelA = MatchEngine(
        p1: config.slots[0].def,
        p2: config.slots[2].def,
        seed: config.seed,
        mode: '2v2',
      ),
      duelB = MatchEngine(
        p1: config.slots[1].def,
        p2: config.slots[3].def,
        seed: config.seed + 0x2b2,
        mode: '2v2',
      );

  MatchEngine engine(TeamDuel duel) => duel == TeamDuel.a ? duelA : duelB;

  TeamSlot slot(int index) => config.slots[index];

  /// The duel a slot fights in, foreground on their phone.
  TeamDuel foregroundDuel(int slotIndex) => slot(slotIndex).duel;

  /// The partner's duel, background on this slot's phone.
  TeamDuel backgroundDuel(int slotIndex) =>
      slot(slotIndex).duel == TeamDuel.a ? TeamDuel.b : TeamDuel.a;

  /// The partner's slot index (0<->1, 2<->3).
  int partnerSlot(int slotIndex) =>
      slotIndex.isEven ? slotIndex + 1 : slotIndex - 1;

  /// The slot index of a duel engine's side: duel A side 0 = slot 0,
  /// side 1 = slot 2; duel B side 0 = slot 1, side 1 = slot 3.
  int slotOf(TeamDuel duel, int side) =>
      duel == TeamDuel.a ? (side == 0 ? 0 : 2) : (side == 0 ? 1 : 3);

  /// True when this duel has decided (its engine recorded a round).
  bool duelOver(TeamDuel duel) => engine(duel).results.isNotEmpty;

  /// The winning slot of a decided duel, or null for a drawn duel.
  int? duelWinnerSlot(TeamDuel duel) {
    final e = engine(duel);
    if (e.results.isEmpty) return null;
    final winner = e.results.first.winner;
    if (winner == null) return null;
    return slotOf(duel, winner);
  }

  /// The losing slot of a decided duel, or null for a drawn duel.
  int? duelLoserSlot(TeamDuel duel) {
    final winner = duelWinnerSlot(duel);
    if (winner == null) return null;
    final e = engine(duel);
    final loserSide = e.results.first.winner == 0 ? 1 : 0;
    return slotOf(duel, loserSide);
  }

  /// The [FighterState] of a slot in its duel engine.
  FighterState fighterOf(int slotIndex) {
    final s = slot(slotIndex);
    return engine(s.duel).fighter(s.duelSide);
  }

  /// Binds [source] as a slot's input (and into its duel engine).
  void bindInput(int slotIndex, InputSource source) {
    inputs[slotIndex] = source;
    final s = slot(slotIndex);
    final e = engine(s.duel);
    if (s.duelSide == 0) {
      e.input1 = source;
    } else {
      e.input2 = source;
    }
  }

  /// One 60 Hz step of the shared match clock: both live duels step
  /// together, then the 2v1 trigger is checked.
  void tick() {
    matchFrames++;
    if (!duelOver(TeamDuel.a)) duelA.tick();
    if (!duelOver(TeamDuel.b)) duelB.tick();
    _maybeJoinTwoVOne();
  }

  /// The 2v1 Finish trigger (§4): only after a duel has ended in a loss,
  /// only when the setting is ON, only once, and never while both duels
  /// are still being fought. The winner joins the partner's ring at the
  /// health they ended with — no heal, no reset.
  void _maybeJoinTwoVOne() {
    if (!config.twoVOneFinish || twoVOneJoined) return;
    final aOver = duelOver(TeamDuel.a);
    final bOver = duelOver(TeamDuel.b);
    if (aOver == bOver) return; // both live, or both ended at once: no 2v1
    final finished = aOver ? TeamDuel.a : TeamDuel.b;
    final live = aOver ? TeamDuel.b : TeamDuel.a;
    final winnerSlot = duelWinnerSlot(finished);
    if (winnerSlot == null) return; // drawn duel: nobody joins
    final winner = fighterOf(winnerSlot);
    final liveEngine = engine(live);
    // The winner joins on their own team's side of the live duel.
    final joinSide = slot(winnerSlot).team == slot(slotOf(live, 0)).team
        ? 0
        : 1;
    liveEngine.joinAlly(
      winner.def,
      side: joinSide,
      hp: winner.hp,
      input: inputs[winnerSlot],
    );
    twoVOneJoined = true;
    twoVOneJoinerSlot = winnerSlot;
  }

  /// The match is over when both duels have decided. A 2v1 decides the
  /// match the moment its duel decides.
  bool get isOver => duelOver(TeamDuel.a) && duelOver(TeamDuel.b);

  /// Duel wins per team (index 0 = team 0, 1 = team 1).
  List<int> get duelWins {
    final wins = [0, 0];
    for (final duel in TeamDuel.values) {
      final w = duelWinnerSlot(duel);
      if (w != null) wins[slot(w).team]++;
    }
    return wins;
  }

  /// Total remaining health percentage per team, at the moment of asking
  /// (the D2 tie-break: the team with more health left across both duels).
  List<double> get teamHealth {
    final totals = [0.0, 0.0];
    for (var i = 0; i < 4; i++) {
      totals[slot(i).team] += fighterOf(i).hpFraction;
    }
    // A 2v1 ally's health counts for their team too.
    for (final e in [duelA, duelB]) {
      final ally = e.ally;
      if (ally != null) {
        totals[_teamOfDuelSide(e, e.allySide)] += ally.hpFraction;
      }
    }
    return totals;
  }

  int _teamOfDuelSide(MatchEngine e, int side) {
    final duel = e == duelA ? TeamDuel.a : TeamDuel.b;
    return slot(slotOf(duel, side)).team;
  }

  /// The team result (D2, ruled Dec 4, 2026): more duel wins; a tie is
  /// decided by total remaining health percentage; a tie on both is a
  /// draw. Returns 0, 1, or null for a draw.
  int? get teamWinner {
    if (!isOver) return null;
    final wins = duelWins;
    if (wins[0] != wins[1]) return wins[0] > wins[1] ? 0 : 1;
    final health = teamHealth;
    if ((health[0] - health[1]).abs() < 1e-9) return null;
    return health[0] > health[1] ? 0 : 1;
  }

  /// True when this slot's duel has ended but the match has not.
  bool spectating(int slotIndex) =>
      duelOver(slot(slotIndex).duel) && !isOver;

  /// The one-line partner status for the status strip (§2): winning,
  /// even, losing, done, or replaced by a bot.
  String partnerStatus(int slotIndex) {
    final partner = partnerSlot(slotIndex);
    if (botTakeover.contains(partner)) return 'Partner replaced by bot';
    final duel = slot(partner).duel;
    if (duelOver(duel)) {
      return duelWinnerSlot(duel) == partner
          ? 'Partner won their duel'
          : 'Partner lost their duel';
    }
    final mine = fighterOf(partner);
    final foe = engine(duel).fighter(1 - slot(partner).duelSide);
    if (mine.hpFraction > foe.hpFraction + 0.15) return 'Partner winning';
    if (foe.hpFraction > mine.hpFraction + 0.15) return 'Partner down';
    return 'Partner even';
  }

  /// A slot's connection dropped mid-match (§11): a bot takes over the
  /// fighter in place, at the same health. The match continues.
  void disconnect(int slotIndex) {
    if (disconnectedAt.containsKey(slotIndex)) return;
    disconnectedAt[slotIndex] = matchFrames;
    botTakeover.add(slotIndex);
    bindInput(
      slotIndex,
      CpuInput(
        CpuBrain(
          def: slot(slotIndex).def,
          difficulty: config.difficulty,
          seed: config.seed ^ slotIndex,
        ),
        side: slot(slotIndex).duelSide,
      ),
    );
  }

  /// A disconnected slot comes back. Within the rejoin window their
  /// fighter is restored (the bot held it meanwhile); past it, the match
  /// counts as their loss. Returns true when the rejoin restored the
  /// fighter.
  bool rejoin(int slotIndex, InputSource source) {
    final at = disconnectedAt[slotIndex];
    if (at == null) return false;
    disconnectedAt.remove(slotIndex);
    botTakeover.remove(slotIndex);
    if (matchFrames - at > rejoinWindowSeconds * MatchEngine.ticksPerSecond) {
      forfeit(slotIndex);
      return false;
    }
    bindInput(slotIndex, source);
    return true;
  }

  /// Counts the slot's duel as a loss: their fighter is knocked out, so
  /// the duel's next tick ends the round.
  void forfeit(int slotIndex) {
    forfeited.add(slotIndex);
    final s = slot(slotIndex);
    final e = engine(s.duel);
    if (twoVOneJoinerSlot == slotIndex && e.ally != null) {
      e.ally!.hp = 0;
    } else {
      e.fighter(s.duelSide).hp = 0;
    }
  }

  /// The match summary for the team result screen.
  Map<String, dynamic> summary() => {
    'mode': '2v2',
    'two_v_one_finish': config.twoVOneFinish,
    'two_v_one_joined': twoVOneJoined,
    'duel_a_winner': duelWinnerSlot(TeamDuel.a),
    'duel_b_winner': duelWinnerSlot(TeamDuel.b),
    'duel_wins': duelWins,
    'team_health': teamHealth,
    'team_winner': teamWinner,
    'frames': matchFrames,
  };
}
