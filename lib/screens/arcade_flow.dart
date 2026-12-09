// Navigation for Arcade and Quick Fight (spec 4.5, 4.10). Real: character select -> how to play (first time)
// -> [VS splash -> fight] x 12 with continues -> run end -> initials (top 10 only) -> high scores ->
// feedback -> title; Quick Fight with feedback every third fight. Every step awaits a named route, and a
// kiosk "return to title" (new session id) or a back press ends the flow cleanly. A FlowBackdrop route sits
// under the whole flow, so the title never flashes between steps (VS -> fight -> result -> next VS).
import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../game/arcade.dart';
import '../game/fighter.dart';
import '../game/cpu_brain.dart';
import '../game/input.dart';
import '../game/records.dart';
import '../game/team_match.dart';
import '../game/survive.dart';
import '../net/omni_node.dart';
import '../net/pvp_match_reference.dart';
import '../npc/zodiac_offline.dart';
import 'brawler_ui.dart';
import 'character_select_screen.dart';
import 'feedback_screen.dart';
import 'fighter_screen.dart';
import 'game_over_screen.dart';
import 'high_scores_screen.dart';
import 'how_to_play_screen.dart';
import 'initials_screen.dart';
import 'run_end_screen.dart';
import 'survive_end_screen.dart';
import 'team_fight_screen.dart';
import 'team_qr_screen.dart';
import 'team_setup_screen.dart';
import 'versus_splash.dart';

class ArcadeFlow {
  ArcadeFlow._();

  static bool _busy = false;
  static final Random _rng = Random();

  static int get _session => appState.kiosk.session.id;

  static Future<void> startArcade() => _guard(_arcade);
  static Future<void> startQuickFight() => _guard(_quick);
  static Future<void> startQuickFight2v2() => _guard(_quick2v2);
  static Future<void> startSurvive() => _guard(_survive);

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


  // 2v2 Quick Fight (spec v0.2 §5, §9): mode select (with the 2v1 Finish
  // toggle) -> pick your fighter -> bot fills for the other three slots
  // (matchmaking groups by the setting; empty slots fill with bots after
  // 20 s, and in this slice the fill is immediate) -> 3 s team confirm
  // -> linked-duel fight -> team result -> Rematch / Quick Fight Again /
  // Leave. 1v1 stays untouched: picking it here runs the existing _quick
  // flow. Hosting by QR issues a real match reference + code and starts
  // the match with bot fills for the slots nobody joined (remote join
  // into a 2v2 lobby is the T14 follow-up).
  static Future<void> _quick2v2() async {
    final session = _session;
    final choice = await pushNamedPage<TeamModeChoice>(
      Routes.teamMode,
      const TeamModeSelectScreen(lastMode: '2v2'),
    );
    if (choice == null || session != _session) return;
    if (choice.mode == '1v1') {
      await _quick();
      return;
    }
    final player = await _pickPlayer(session);
    if (player == null || session != _session) return;
    if (!await _howToPlayIfNeeded(session)) return;

    var seed = _rng.nextInt(1 << 31);
    var twoVOneFinish = choice.twoVOneFinish;
    if (choice.mode == '2v2-qr') {
      final ref = await pushNamedPage<PvpMatchReference>(
        Routes.teamQr,
        TeamQrHostScreen(
          hostId: await _hostId(),
          mode: '2v2',
          twoVOneFinish: twoVOneFinish,
        ),
      );
      if (ref == null || session != _session) return;
      twoVOneFinish = ref.twoVOneFinish;
    }

    while (true) {
      final slots = _botFillSlots(player, seed, twoVOneFinish);
      final confirmed = await pushNamedPage<bool>(
        Routes.teamConfirm,
        TeamConfirmScreen(slots: slots, twoVOneFinish: twoVOneFinish),
      );
      if (confirmed != true || session != _session) return;
      final match = TeamMatch(
        TeamMatchConfig(
          slots: slots,
          twoVOneFinish: twoVOneFinish,
          seed: seed,
        ),
      );
      final touch = TouchInput();
      final keys = KeyboardInput();
      match.bindInput(0, MergedInput([touch, keys]));
      for (var i = 1; i < 4; i++) {
        match.bindInput(
          i,
          CpuInput(
            CpuBrain(def: slots[i].def, difficulty: 0.5, seed: seed ^ i),
            side: slots[i].duelSide,
          ),
        );
      }
      final out = await pushNamedPage<TeamFightOutcome>(
        Routes.teamFight,
        TeamFightScreen(
          config: TeamFightConfig(
            match: match,
            localSlot: 0,
            touch: touch,
            keys: keys,
          ),
        ),
      );
      if (out == null || session != _session) return;
      appState.quickFights++;
      if (out.next == 'leave') break;
      seed = _rng.nextInt(1 << 31);
      if (out.next == 'again') {
        // Quick Fight Again: fresh fills, fresh seed, same setting.
        continue;
      }
      // Rematch: same teams (same fighters), fresh seed.
    }
    _toTitle();
  }

  /// The host's public identifier for the QR match reference: the first
  /// 16 hex chars of this phone's identity key when one exists, else a
  /// plain 'host'. Never a secret — a public key prefix is public.
  static Future<String> _hostId() async {
    try {
      final identity = await omniNode.loadIdentity();
      final pub = identity?.pubkeyHex ?? '';
      if (pub.length >= 16) return pub.substring(0, 16);
    } catch (_) {}
    return 'host';
  }

  /// The four 2v2 slots: the local player in slot 0, bot fills in 1..3
  /// (distinct zodiac signs, never the player's sign).
  static List<TeamSlot> _botFillSlots(
    FighterDef player,
    int seed,
    bool twoVOneFinish,
  ) {
    final rng = Random(seed);
    final pool = List<String>.from(zodiacSigns)..remove(player.sign);
    pool.shuffle(rng);
    return [
      TeamSlot(index: 0, name: 'You', def: player, isLocal: true),
      TeamSlot(
        index: 1,
        name: 'Partner',
        def: offlineFighter(pool[0])!,
        isBot: true,
      ),
      TeamSlot(
        index: 2,
        name: 'Rival A',
        def: offlineFighter(pool[1])!,
        isBot: true,
      ),
      TeamSlot(
        index: 3,
        name: 'Rival B',
        def: offlineFighter(pool[2])!,
        isBot: true,
      ),
    ];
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
}
