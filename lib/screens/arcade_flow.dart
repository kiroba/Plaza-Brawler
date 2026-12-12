// Navigation for Arcade and Quick Fight (spec 4.5, 4.10). Real: character select -> how to play (first time)
// -> [VS splash -> fight] x 12 with continues -> run end -> initials (top 10 only) -> high scores ->
// feedback -> title; Quick Fight with feedback every third fight. Every step awaits a named route, and a
// kiosk "return to title" (new session id) or a back press ends the flow cleanly. A FlowBackdrop route sits
// under the whole flow, so the title never flashes between steps (VS -> fight -> result -> next VS).
import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import 'package:brawler_core/game/arcade.dart';
import 'package:brawler_core/game/coop.dart';
import 'package:brawler_core/game/endless.dart';
import 'package:brawler_core/game/fighter.dart';
import 'package:brawler_core/game/records.dart';
import 'package:brawler_core/game/survive.dart';
import '../net/omni_node.dart';
import 'brawler_ui.dart';
import 'character_select_screen.dart';
import 'endless_end_screen.dart';
import 'feedback_screen.dart';
import 'fighter_screen.dart';
import 'game_over_screen.dart';
import 'high_scores_screen.dart';
import 'how_to_play_screen.dart';
import 'initials_screen.dart';
import 'run_end_screen.dart';
import 'survive_end_screen.dart';
import 'versus_splash.dart';

class ArcadeFlow {
  ArcadeFlow._();

  static bool _busy = false;

  /// Test-only: release the flow guard. A test that abandons a flow
  /// mid-flight (e.g. stopping at the fight screen) leaves [_busy] set,
  /// and the next tap would be ignored.
  @visibleForTesting
  static void resetForTest() {
    _busy = false;
  }
  static final Random _rng = Random();

  static int get _session => appState.kiosk.session.id;

  static Future<void> startArcade() => _guard(_arcade);
  static Future<void> startQuickFight() => _guard(_quick);
  static Future<void> startSurvive() => _guard(_survive);
  static Future<void> startEndless() => _guard(_endless);

  static Future<void> _guard(Future<void> Function() f) async {
    if (_busy) return;
    _busy = true;
    final backdrop = brawlerRoute<void>(
      Routes.flow,
      (_) => const FlowBackdrop(),
    );
    final nav = navigatorKey.currentState;
    if (nav != null) unawaited(nav.push(backdrop));
    try {
      await f();
    } finally {
      _busy = false;
      _dropBackdrop(backdrop);
    }
  }

  /// Takes the backdrop away when the flow ends some other way than [_toTitle] (back press, kiosk reset
  /// already popped everything, a null result).
  static void _dropBackdrop(Route<void> backdrop) {
    final nav = navigatorKey.currentState;
    if (nav == null || !backdrop.isActive) return;
    if (backdrop.isCurrent) {
      nav.pop();
    } else {
      nav.removeRoute(backdrop);
    }
  }

  static void _toTitle() {
    navigatorKey.currentState?.popUntil((r) => r.isFirst);
    if (appState.kioskOn) appState.kiosk.resetSession();
  }

  /// The player's fighter: the LPE profile's own sign if it ever has one, else the sign picked here.
  static Future<FighterDef?> _pickPlayer(int session) async {
    if (!appState.kioskOn) {
      final lpeSign = omniNode.lpeSign;
      if (lpeSign != null) return omniNode.playerFighter(lpeSign);
    }
    final sign = await pushNamedPage<String>(
      Routes.select,
      CharacterSelectScreen(
        title: 'CHOOSE YOUR FIGHTER',
        preselected: appState.kioskOn ? null : appState.chosenSign,
      ),
    );
    if (sign == null || session != _session) return null;
    await appState.setChosenSign(sign);
    return omniNode.playerFighter(sign);
  }

  static Future<bool> _howToPlayIfNeeded(int session) async {
    if (!appState.needsHowToPlay) return true;
    final ok = await pushNamedPage<bool>(
      Routes.howToPlay,
      const HowToPlayScreen(),
    );
    return ok == true && session == _session;
  }

  static Future<void> _arcade() async {
    final session = _session;
    final player = await _pickPlayer(session);
    if (player == null) return;
    if (!await _howToPlayIfNeeded(session)) return;

    final seed = appState.kioskOn
        ? appState.kiosk.session.runSeed
        : _rng.nextInt(1 << 31);
    final run = ArcadeRun(seed: seed, player: player);
    while (!run.finished) {
      final opp = await omniNode.opponent(run.currentSign, run.fightSeed);
      if (session != _session) return;
      final go = await pushNamedPage<bool>(
        Routes.versus,
        VersusSplash(
          p1: player,
          p2: opp,
          subtitle: run.atBoss
              ? 'FINAL FIGHT'
              : 'FIGHT ${run.reached} OF ${run.length}',
        ),
      );
      if (go != true || session != _session) return;
      final out = await pushNamedPage<FightOutcome>(
        Routes.fight,
        FighterScreen(
          config: FightConfig(
            p1: player,
            p2: opp,
            seed: run.fightSeed,
            mode: 'arcade',
            difficulty: run.difficulty,
            run: run,
          ),
        ),
      );
      if (out == null || session != _session) return;
      final status = run.onFightEnd(playerWon: out.playerWon);
      if (status == RunStatus.lostAwaitingContinue) {
        final cont = await _askContinue(run);
        if (cont == null || session != _session) return;
        if (cont) {
          run.useContinue();
        } else {
          run.endRun();
        }
      }
    }
    await _runEnd(run, session);
  }

  static Future<bool?> _askContinue(ArcadeRun run) async {
    final ctx = navigatorKey.currentContext;
    if (ctx == null) return null;
    return showDialog<bool>(
      context: ctx,
      barrierDismissible: false,
      routeSettings: const RouteSettings(name: Routes.dialog),
      builder: (c) => AlertDialog(
        backgroundColor: BrawlerColors.panel,
        title: const Text(
          'CONTINUE?',
          style: TextStyle(
            color: BrawlerColors.gold,
            fontWeight: FontWeight.w900,
          ),
        ),
        content: Text(
          'Continues left: ${run.continuesLeft}\nScore so far: ${run.score}\n'
          'Continuing refights this opponent.',
          style: const TextStyle(color: Colors.white),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('END RUN'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('CONTINUE'),
          ),
        ],
      ),
    );
  }

  /// 1P or 2P, before the fight. 2P is the co-op model (each player their
  /// own battlefield on their own phone); the partner link itself is the
  /// next slice, so 2P starts unlinked and the HUD says so.
  static Future<int?> _askPlayers() async {
    final ctx = navigatorKey.currentContext;
    if (ctx == null) return null;
    return showDialog<int>(
      context: ctx,
      barrierDismissible: false,
      routeSettings: const RouteSettings(name: Routes.dialog),
      builder: (c) => AlertDialog(
        backgroundColor: BrawlerColors.panel,
        title: const Text(
          'ENDLESS — HOW MANY PLAYERS?',
          style: TextStyle(
            color: BrawlerColors.gold,
            fontWeight: FontWeight.w900,
          ),
        ),
        content: const Text(
          '1 player fights the waves alone.\n'
          '2 players fight side by side, each on their own phone.',
          style: TextStyle(color: Colors.white),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, 1),
            child: const Text('1 PLAYER'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, 2),
            child: const Text('2 PLAYERS'),
          ),
        ],
      ),
    );
  }

  static Future<void> _runEnd(ArcadeRun run, int session) async {
    // The boss win unlocks the secret roster. Persist before the run-end
    // screen so it can announce a fresh unlock.
    final newlyUnlocked =
        run.status == RunStatus.won && !appState.bossBeaten;
    if (run.status == RunStatus.won) await appState.markBossBeaten();
    final seen = await pushNamedPage<bool>(
      Routes.runEnd,
      RunEndScreen(run: run, secretUnlocked: newlyUnlocked),
    );
    if (seen == null || session != _session) return;

    if (await appState.highScores.qualifies(run.score)) {
      if (session != _session) return;
      final initials = await pushNamedPage<String>(
        Routes.initials,
        InitialsScreen(score: run.score),
      );
      if (session != _session) return;
      if (initials != null) {
        final entry = HighScoreEntry(
          initials: initials,
          score: run.score,
          sign: run.player.sign,
          reached: run.reached,
          ts: DateTime.now().millisecondsSinceEpoch,
        );
        final rank = await appState.highScores.add(entry);
        omniNode.dispatchEvent('ARCADE_SCORE', {
          'initials': HighScoreRules.cleanInitials(initials),
          'score': run.score,
          'sign': run.player.sign,
          'reached': run.reached,
          'rank': rank,
        });
        if (session != _session) return;
        await pushNamedPage<void>(
          Routes.highScores,
          HighScoresScreen(highlightTs: entry.ts),
        );
        if (session != _session) return;
      }
    }

    await pushNamedPage<bool>(
      Routes.feedback,
      FeedbackScreen(
        mode: 'arcade',
        sign: run.player.sign,
        reached: run.reached,
        score: run.score,
      ),
    );
    if (session != _session) return;
    _toTitle();
  }

  static Future<void> _quick() async {
    final session = _session;
    final player = await _pickPlayer(session);
    if (player == null) return;
    final plaza = await omniNode.plazaChallenger();
    if (session != _session) return;
    final pick = await pushNamedPage<String>(
      Routes.select,
      CharacterSelectScreen(
        title: 'CHOOSE OPPONENT',
        opponentMode: true,
        plaza: plaza,
      ),
    );
    if (pick == null || session != _session) return;
    if (!await _howToPlayIfNeeded(session)) return;

    var seed = _rng.nextInt(1 << 31);
    final opp = pick == 'plaza' && plaza != null
        ? plaza
        : await omniNode.opponent(pick, seed);
    if (session != _session) return;
    final go = await pushNamedPage<bool>(
      Routes.versus,
      VersusSplash(p1: player, p2: opp, subtitle: 'QUICK FIGHT'),
    );
    if (go != true || session != _session) return;

    while (true) {
      final out = await pushNamedPage<FightOutcome>(
        Routes.fight,
        FighterScreen(
          config: FightConfig(
            p1: player,
            p2: opp,
            seed: seed,
            mode: 'quick',
            difficulty: 0.5,
          ),
        ),
      );
      if (out == null || session != _session) return;
      appState.quickFights++;
      final next = await pushNamedPage<String>(
        Routes.gameOver,
        GameOverScreen(won: out.playerWon, player: player, opponent: opp),
      );
      if (session != _session) return;
      if (appState.quickFights % 3 == 0) {
        await pushNamedPage<bool>(
          Routes.feedback,
          FeedbackScreen(
            mode: 'quick',
            sign: player.sign,
            reached: 0,
            score: 0,
          ),
        );
        if (session != _session) return;
      }
      if (next != 'retry') break;
      seed = _rng.nextInt(1 << 31);
    }
    _toTitle();
  }

  static Future<void> _survive() async {
    final session = _session;
    final player = await _pickPlayer(session);
    if (player == null) return;
    if (!await _howToPlayIfNeeded(session)) return;

    final seed = appState.kioskOn
        ? appState.kiosk.session.runSeed
        : _rng.nextInt(1 << 31);
    var again = true;
    while (again) {
      final run = SurviveRun(seed: seed, player: player);
      while (!run.finished) {
        final opp = await omniNode.opponent(run.currentSign, run.fightSeed);
        if (session != _session) return;
        final go = await pushNamedPage<bool>(
          Routes.versus,
          VersusSplash(
            p1: player,
            p2: opp,
            subtitle: run.atBoss
                ? 'BOSS FIGHT'
                : 'STAGE ${run.stageNumber}',
          ),
        );
        if (go != true || session != _session) return;
        final out = await pushNamedPage<FightOutcome>(
          Routes.fight,
          FighterScreen(
            config: FightConfig(
              p1: player,
              p2: opp,
              seed: run.fightSeed,
              mode: 'survive',
              difficulty: run.difficulty,
              survive: run,
            ),
          ),
        );
        if (out == null || session != _session) return;
        run.onFightEnd(playerWon: out.playerWon);
      }
      final isNewBest = await appState.recordSurviveBest(
        run.opponentsBeaten,
      );
      final next = await pushNamedPage<String>(
        Routes.surviveEnd,
        SurviveEndScreen(
          run: run,
          best: appState.surviveBest,
          isNewBest: isNewBest,
        ),
      );
      if (next == null || session != _session) return;
      again = next == 'again';
    }
    _toTitle();
  }

  static Future<void> _endless() async {
    final session = _session;
    final players = await _askPlayers();
    if (players == null || session != _session) return;
    final player = await _pickPlayer(session);
    if (player == null) return;
    if (!await _howToPlayIfNeeded(session)) return;

    final seed = appState.kioskOn
        ? appState.kiosk.session.runSeed
        : _rng.nextInt(1 << 31);
    // 2P co-op: each phone fights its own battlefield (CoopRun). The
    // partner link (CoopLink over a PvpSession) is the next slice: until
    // it lands the partner counts as not linked, so the run ends when
    // this side goes down — and the HUD says PARTNER NOT LINKED instead
    // of pretending a partner is there.
    final coop = players == 2 ? CoopRun() : null;
    if (coop != null) coop.onPartnerGone();

    var again = true;
    while (again) {
      final run = EndlessRun(seed: seed, player: player);
      while (!run.finished) {
        final opponents = run.waveOpponents();
        if (session != _session) return;
        final go = await pushNamedPage<bool>(
          Routes.versus,
          VersusSplash(
            p1: player,
            p2: opponents.first,
            subtitle: run.isBossWave ? 'BOSS FIGHT' : 'WAVE ${run.wave}',
          ),
        );
        if (go != true || session != _session) return;
        final out = await pushNamedPage<FightOutcome>(
          Routes.fight,
          FighterScreen(
            config: FightConfig(
              p1: player,
              p2: opponents.first,
              seed: run.fightSeed,
              mode: 'endless',
              difficulty: run.difficulty,
              endless: run,
              endlessExtras: opponents.skip(1).toList(),
              coop: coop,
            ),
          ),
        );
        if (out == null || session != _session) return;
        if (out.playerWon) {
          // Wave cleared: every enemy on screen was KO'd.
          for (var i = 0; i < opponents.length; i++) {
            run.onOpponentKo();
          }
          run.onWaveCleared();
        } else {
          // Player down. 1P ends the run; in 2P the run ends only when
          // both are down — but with no partner link yet the partner
          // counts as gone, so the run ends here too. When the
          // partner-link slice lands, this checks coop.waitingOnPartner
          // first and waits instead of ending.
          coop?.onLocalDown();
          run.onRunOver();
        }
      }
      final next = await pushNamedPage<String>(
        Routes.endlessEnd,
        EndlessEndScreen(run: run),
      );
      if (next == null || session != _session) return;
      again = next == 'again';
    }
    _toTitle();
  }
}
