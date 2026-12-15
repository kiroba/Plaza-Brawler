// 2v2 linked duels model tests (spec v0.2 §1, §5, §11; Defensive
// Publication No. 5). Pure Dart.
import 'package:plaza_brawler/game/fighter.dart';
import 'package:plaza_brawler/game/input.dart';
import 'package:plaza_brawler/game/match_engine.dart';
import 'package:plaza_brawler/game/team_match.dart';
import 'package:plaza_brawler/npc/zodiac_offline.dart';
import 'package:test/test.dart';

FighterDef _f(String sign) => offlineFighter(sign)!;

TeamMatch _match({bool twoVOneFinish = false}) {
  final m = TeamMatch(
    TeamMatchConfig(
      slots: [
        TeamSlot(index: 0, name: 'You', def: _f('aries'), isLocal: true),
        TeamSlot(index: 1, name: 'Partner', def: _f('taurus')),
        TeamSlot(index: 2, name: 'Rival A', def: _f('gemini')),
        TeamSlot(index: 3, name: 'Rival B', def: _f('cancer')),
      ],
      twoVOneFinish: twoVOneFinish,
      seed: 7,
    ),
  );
  // All four slots driven by scripted bots for the model tests.
  for (var i = 0; i < 4; i++) {
    m.bindInput(i, _StillInput());
  }
  return m;
}

/// An input that never presses anything (a duel only ends on its timer).
class _StillInput implements InputSource {
  @override
  FighterIntent poll(MatchSnapshot s) => FighterIntent.none;
}

/// Steps the match past both duels' round intros (a KO set before the
/// fight phase would not be processed until then).
void _pastIntro(TeamMatch m) {
  for (var i = 0; i < MatchEngine.introFrames + 1; i++) {
    m.tick();
  }
}

/// Steps the match until [done] or the frame budget runs out.
void _until(TeamMatch m, bool Function() done, {int maxFrames = 60 * 70}) {
  for (var i = 0; i < maxFrames && !done(); i++) {
    m.tick();
  }
}

void main() {
  group('pairings and viewpoints', () {
    test('pairings are fixed: A is 0v2, B is 1v3; teams are 0,1 and 2,3', () {
      final m = _match();
      expect(m.slot(0).duel, TeamDuel.a);
      expect(m.slot(2).duel, TeamDuel.a);
      expect(m.slot(1).duel, TeamDuel.b);
      expect(m.slot(3).duel, TeamDuel.b);
      expect(m.slot(0).team, 0);
      expect(m.slot(1).team, 0);
      expect(m.slot(2).team, 1);
      expect(m.slot(3).team, 1);
      expect(m.foregroundDuel(0), TeamDuel.a);
      expect(m.backgroundDuel(0), TeamDuel.b);
      expect(m.foregroundDuel(1), TeamDuel.b);
      expect(m.backgroundDuel(1), TeamDuel.a);
      expect(m.partnerSlot(0), 1);
      expect(m.partnerSlot(3), 2);
    });
  });

  group('duel end and team scoring', () {
    test('a duel ends on its timer and the team result follows D2', () {
      final m = _match();
      _pastIntro(m);
      // Force duel A to end now: knock out slot 2.
      m.duelA.p2.hp = 0;
      m.tick();
      expect(m.duelOver(TeamDuel.a), isTrue);
      expect(m.duelWinnerSlot(TeamDuel.a), 0);
      expect(m.isOver, isFalse);
      expect(m.spectating(0), isTrue);
      // Duel B: knock out slot 1, so team 1 wins duel B (slot 3 wins).
      // Slot 0 is hurt first, so the 1-1 tie-break on health goes to team 1.
      m.fighterOf(0).hp = m.fighterOf(0).maxHp ~/ 2;
      m.duelB.p1.hp = 0;
      m.tick();
      expect(m.isOver, isTrue);
      // One duel each: tie-break is total remaining health.
      expect(m.duelWins, [1, 1]);
      expect(m.teamWinner, 1);
    });

    test('two duel wins beats one, whatever the health', () {
      final m = _match();
      _pastIntro(m);
      m.duelA.p2.hp = 0;
      m.tick();
      m.duelB.p2.hp = 0;
      m.tick();
      expect(m.duelWins, [2, 0]);
      expect(m.teamWinner, 0);
    });

    test('identical health on a 1-1 split is a draw', () {
      final m = _match();
      // Both duels end by timeout with full health on both sides: each
      // engine times out with equal fractions, so both duels draw.
      _until(m, () => m.isOver);
      expect(m.duelWinnerSlot(TeamDuel.a), isNull);
      expect(m.duelWinnerSlot(TeamDuel.b), isNull);
      expect(m.teamWinner, isNull);
    });
  });

  group('2v1 Finish', () {
    test('OFF: no join happens when a duel ends', () {
      final m = _match(twoVOneFinish: false);
      _pastIntro(m);
      m.duelA.p2.hp = 0;
      m.tick();
      expect(m.twoVOneJoined, isFalse);
      expect(m.duelB.ally, isNull);
    });

    test('ON: winner joins the live duel at the health they ended with', () {
      final m = _match(twoVOneFinish: true);
      _pastIntro(m);
      // Slot 0 wins duel A with 40 hp left.
      m.duelA.p1.hp = 40;
      m.duelA.p2.hp = 0;
      m.tick();
      expect(m.twoVOneJoined, isTrue);
      expect(m.duelB.ally, isNotNull);
      expect(m.duelB.ally!.hp, 40);
      expect(m.duelB.allySide, 0); // slot 0's team is side 0 of duel B
      expect(m.twoVOneJoinerSlot, 0);
    });

    test('no join when both duels end at the same moment', () {
      final m = _match(twoVOneFinish: true);
      _pastIntro(m);
      m.duelA.p2.hp = 0;
      m.duelB.p2.hp = 0;
      m.tick();
      expect(m.twoVOneJoined, isFalse);
      expect(m.duelA.ally, isNull);
      expect(m.duelB.ally, isNull);
    });

    test('no join while both duels are still live', () {
      final m = _match(twoVOneFinish: true);
      for (var i = 0; i < 120; i++) {
        m.tick();
      }
      expect(m.twoVOneJoined, isFalse);
    });

    test('the 2v1 decides the match', () {
      final m = _match(twoVOneFinish: true);
      _pastIntro(m);
      m.duelA.p1.hp = 40;
      m.duelA.p2.hp = 0;
      m.tick();
      expect(m.twoVOneJoined, isTrue);
      // The lone fighter (slot 3) is knocked out in the 2v1.
      m.duelB.p2.hp = 0;
      m.tick();
      expect(m.duelOver(TeamDuel.b), isTrue);
      expect(m.isOver, isTrue);
      expect(m.duelWinnerSlot(TeamDuel.b), 1); // slot 1 wins duel B
      expect(m.teamWinner, 0);
    });
  });

  group('disconnects and rejoin', () {
    test('disconnect hands the slot to a bot; rejoin inside the window restores it', () {
      final m = _match();
      final mine = _StillInput();
      m.bindInput(1, mine);
      m.disconnect(1);
      expect(m.botTakeover, contains(1));
      expect(m.partnerStatus(0), 'Partner replaced by bot');
      for (var i = 0; i < 60; i++) {
        m.tick();
      }
      expect(m.rejoin(1, mine), isTrue);
      expect(m.botTakeover, isNot(contains(1)));
      expect(m.forfeited, isEmpty);
    });

    test('rejoin past 30 seconds forfeits the slot', () {
      final m = _match();
      m.disconnect(1);
      for (var i = 0; i < 31 * 60; i++) {
        if (m.isOver) break;
        m.tick();
      }
      expect(m.rejoin(1, _StillInput()), isFalse);
      expect(m.forfeited, contains(1));
    });
  });

  group('partner status', () {
    test('status strip reads winning / losing from health', () {
      final m = _match();
      m.fighterOf(1).hp = 10;
      expect(m.partnerStatus(0), 'Partner down');
      m.fighterOf(1).hp = m.fighterOf(1).maxHp;
      m.fighterOf(3).hp = 10;
      expect(m.partnerStatus(0), 'Partner winning');
    });
  });
}
