// Fight screen (spec 4.3, 4.10): a thin view over the pure-Dart MatchEngine, stepped at a fixed 60 Hz from a
// Ticker. Real: HUD (HP, meter, centred timer, round pips, arcade score), touch pad (directional stick
// + attack buttons, each >= 56 dp) through TouchInput, desktop keys through KeyboardInput, CPU through CpuBrain, signed
// FIGHTER_MATCH_START / FIGHTER_ROUND_END events and the match summary saved via MatchShare, kiosk pause,
// and the CPU-vs-CPU attract loop. Placeholder art (lib/art/fighter_painter.dart). Hit-stop and KO slow-mo
// (lib/game/hit_feel.dart) only decide WHEN the engine ticks, so the engine stays deterministic; the K.O.
// banner waits for the slow-mo. Sounds (hit / block / KO) play in player fights, not in the attract loop.
import 'dart:math';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../art/fighter_painter.dart';
import 'package:brawler_core/audio/sfx.dart';
import 'package:brawler_core/game/arcade.dart';
import 'package:brawler_core/game/coop.dart';
import 'package:brawler_core/game/cpu_brain.dart';
import 'package:brawler_core/game/endless.dart';
import 'package:brawler_core/game/fighter.dart';
import 'package:brawler_core/game/survive.dart';
import 'package:brawler_core/game/stages.dart';
import 'package:brawler_core/game/gamepad_input.dart';
import 'package:brawler_core/game/hit_feel.dart';
import 'package:brawler_core/game/input.dart';
import 'package:brawler_core/game/match_engine.dart';
import 'package:brawler_core/game/moves.dart';
import 'package:brawler_core/game/specials.dart';
import '../input/gamepad_bridge.dart';
import '../net/omni_node.dart';
import 'package:brawler_core/net/pvp_lockstep.dart';
import '../npc/omnimind.dart';
import 'brawler_ui.dart';
import 'how_to_play_screen.dart';
import 'settings_screen.dart';

/// Everything a fight needs.
class FightConfig {
  final FighterDef p1;
  final FighterDef p2;
  final int seed;

  /// 'arcade' | 'quick' | 'attract' | 'survive' | 'endless'
  final String mode;

  /// CPU difficulty for P2 (0..1).
  final double difficulty;

  /// The arcade run (for the live score in the HUD and round scoring), or null.
  final ArcadeRun? run;

  /// The survive run (for the live stage in the HUD and round scoring), or null.
  final SurviveRun? survive;

  /// The endless run (for the live wave in the HUD and wave scaling), or null.
  final EndlessRun? endless;

  /// The endless wave's extra opponents beyond P2 (wave 2+). The flow
  /// passes them here — the screen spawns them on the engine with CPU
  /// brains at the run's difficulty and scaling.
  final List<FighterDef> endlessExtras;

  /// The 2P co-op run (partner status in the HUD), or null for 1P.
  final CoopRun? coop;

  /// S2 lockstep driver when this is a PvP match (null for solo/attract).
  /// The lobby creates it over the S1 session; this screen attaches the
  /// engine and pumps it instead of polling a CPU for P2.
  final PvpLockstep? lockstep;

  const FightConfig({
    required this.p1,
    required this.p2,
    required this.seed,
    this.mode = 'quick',
    this.difficulty = 0.5,
    this.run,
    this.survive,
    this.endless,
    this.endlessExtras = const [],
    this.coop,
    this.lockstep,
  });

  bool get attract => mode == 'attract';

  bool get pvp => lockstep != null;

  /// The side the local player drives in PvP: host is P1 (0), guest P2 (1).
  int get localSide => lockstep?.isHost == false ? 1 : 0;
}

/// What the fight screen pops with.
class FightOutcome {
  final bool playerWon;
  final Map<String, dynamic> summary;

  /// Local player's HP / max HP at fight end. Endless carries this into
  /// the next wave (plus the wave-clear refill); other modes ignore it.
  final int playerHp;
  final int playerMaxHp;
  const FightOutcome({
    required this.playerWon,
    required this.summary,
    this.playerHp = 0,
    this.playerMaxHp = 0,
  });
}

class FighterScreen extends StatefulWidget {
  final FightConfig config;
  const FighterScreen({super.key, required this.config});

  @override
  State<FighterScreen> createState() => _FighterScreenState();
}

class _FighterScreenState extends State<FighterScreen>
    with SingleTickerProviderStateMixin {
  static const int _stepMicros = 1000000 ~/ MatchEngine.ticksPerSecond;

  final TouchInput _touch = TouchInput();
  final KeyboardInput _keys = KeyboardInput();
  final GamepadInput _pad = GamepadInput();
  late final GamepadBridge _padBridge = GamepadBridge(_pad);
  final FocusNode _focus = FocusNode();
  late MatchEngine _engine;

  /// Test seam: the live engine, so entrypoint tests can assert what
  /// real input actually did (e.g. a projectile fired) instead of
  /// guessing from pixels.
  @visibleForTesting
  MatchEngine get engineForTest => _engine;

  /// The fighter this screen's touch pad drives (P2 for a PvP guest).
  FighterState get _localFighter =>
      _cfg.localSide == 1 ? _engine.p2 : _engine.p1;
  late FightConfig _cfg;
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  int _acc = 0;
  bool _paused = false;

  /// True when the pause came from the pause button (full menu). The kiosk
  /// auto-pause leaves this false and shows the plain tap-to-resume overlay
  /// instead, so demo-day tables never get Settings or Quit.
  bool _pauseMenu = false;
  bool _ended = false;
  final List<int> _flash = [0, 0];
  final List<int> _sparkFrames = [0, 0];
  final List<Color> _sparkColors = [Colors.white, Colors.white];
  String _bannerText = '';
  Color _bannerColor = Colors.white;
  int _bannerFrames = 0;
  final List<String> _lastSpecial = ['', ''];

  /// Decoded pack sprites by asset path for fighters wearing a pack binding.
  final Map<String, ui.Image> _spriteImages = {};
  ui.Image? _stageImage;

  /// Decoded frames of the looping animated stage for this match. Empty
  /// until the animated asset loads — the still [_stageImage] paints first.
  final List<ui.Image> _stageFrames = [];

  /// Engine steps elapsed this match; drives the stage loop (see
  /// StageFrameSelector). Advanced in [_afterStep], once per engine step.
  int _stageStep = 0;
  String? _stageAsset;
  int _shakeFrames = 0;
  final HitFeel _feel = HitFeel();
  final Random _fxRng = Random(7);
  int _attractRound = 0;

  @override
  void initState() {
    super.initState();
    _cfg = widget.config;
    _touch.onActivity = appState.kiosk.noteActivity;
    _pad.onActivity = appState.kiosk.noteActivity;
    _padBridge.start();
    _engine = _newEngine(_cfg);
    // Visible refill pop at the wave transition: "+N HP" over the fight
    // start when the wave-clear refill actually healed something.
    final refill =
        _cfg.mode == 'endless' ? (_cfg.endless?.lastRefillAmount ?? 0) : 0;
    if (refill > 0) {
      _bannerText = '+$refill HP';
      _bannerColor = const Color(0xFF69F0AE);
      _bannerFrames = 110;
    }
    _loadSprites(_cfg);
    _loadStage(_cfg);
    final lockstep = _cfg.lockstep;
    if (lockstep != null) {
      lockstep.attach(_engine);
      lockstep.onAbort = _onPvpAbort;
    }
    if (!_cfg.attract) appState.onPauseFight = _pauseFromKiosk;
    _ticker = createTicker(_onTick)..start();
  }

  @override
  void dispose() {
    _cfg.lockstep?.leave();
    _cfg.lockstep?.dispose();
    _ticker.dispose();
    _padBridge.dispose();
    _focus.dispose();
    if (appState.onPauseFight == _pauseFromKiosk) appState.onPauseFight = null;
    super.dispose();
  }

  /// Decodes the three-quarter sprites of any pack-bound fighters in [c].
  /// Failures leave the fighter painted; loads finish whenever they finish.
  void _loadSprites(FightConfig c) {
    for (final def in [c.p1, c.p2]) {
      final binding = def.sprite;
      if (binding == null || _spriteImages.containsKey(binding.bodyAsset)) {
        continue;
      }
      loadFighterSpriteImage(binding.bodyAsset).then((img) {
        if (img != null && mounted) {
          setState(() => _spriteImages[binding.bodyAsset] = img);
        }
      });
    }
  }

  void _loadStage(FightConfig c) {
    final asset = Stages.forMatch(
      p1Element: c.p1.element,
      p2Element: c.p2.element,
      seed: c.seed,
    );
    if (asset == _stageAsset) return;
    _stageAsset = asset;
    _stageImage = null;
    _stageFrames.clear();
    _stageStep = 0;
    // Animated first: a decoded loop replaces the still. Either load
    // failing leaves the still (then the gradient) — a stage that fails
    // to load never breaks a match.
    final animated = Stages.animatedFor(asset);
    loadAnimatedStageImage(animated).then((frames) {
      if (frames.isNotEmpty && mounted && _stageAsset == asset) {
        setState(() {
          _stageFrames
            ..clear()
            ..addAll(frames);
        });
      }
    });
    loadFighterSpriteImage(asset).then((img) {
      if (img != null && mounted && _stageAsset == asset) {
        setState(() => _stageImage = img);
      }
    });
  }

  MatchEngine _newEngine(FightConfig c) {
    final InputSource p1 = c.attract
        ? CpuInput(
            CpuBrain(def: c.p1, difficulty: 0.6, seed: c.seed ^ 0x51),
            side: 0,
          )
        : MergedInput([_touch, _keys, _pad]);
    // PvP (S2): no CPU on either side — the lockstep driver steps the
    // engine with both players' intents via tickWith. input1 stays wired
    // as the local sampler the driver polls each tick.
    final InputSource? p2 = c.pvp
        ? null
        : CpuInput(
            CpuBrain(def: c.p2, difficulty: c.difficulty, seed: c.seed),
            side: 1,
          );
    final engine = MatchEngine(
      p1: c.p1,
      p2: c.p2,
      input1: p1,
      input2: p2,
      seed: c.seed,
      mode: c.mode,
    );
    // Endless: HP carries across waves. Wave 1 starts full; later waves
    // start at the HP left standing last wave plus the refill the run
    // already applied (EndlessRun.onWaveCleared). Endless only — every
    // other mode starts full, as before.
    if (c.mode == 'endless' && c.endless?.playerHp != null) {
      engine.p1.hp = c.endless!.playerHp!.clamp(0, engine.p1.maxHp);
    }
    // Endless wave 2+ has more than one opponent on screen: the extras
    // the flow passed in fight with CPU brains at the run's difficulty
    // and scaling. Without them a wave would play as a plain 1v1.
    if (c.endless != null) {
      for (var i = 0; i < c.endlessExtras.length; i++) {
        final def = c.endlessExtras[i];
        engine.addExtra(
          def,
          hpScale: c.endless!.hpScale,
          damageScale: c.endless!.damageScale,
          input: CpuInput(
            CpuBrain(
              def: def,
              difficulty: c.endless!.difficulty,
              seed: c.seed + 101 * (i + 1),
            ),
            side: 2 + i,
          ),
        );
      }
    }
    return engine;
  }

  /// Boss waves: Ophiuchus spawns minions as his health falls (75/50/25%).
  /// The run owns the minion list and counts what is out; the screen
  /// spawns what is due after each engine step.
  void _spawnEndlessMinions() {
    final run = _cfg.endless;
    if (run == null || !run.isBossWave) return;
    if (_engine.phase != MatchPhase.fight) return;
    final due = run.minionsDue(_engine.p2.hpFraction);
    while (run.minionsSpawned < due) {
      final def = run.nextMinion();
      if (def == null) return;
      _engine.addExtra(
        def,
        hpScale: EndlessTuning.minionHpScale,
        damageScale: EndlessTuning.minionDamageScale,
        input: CpuInput(
          CpuBrain(
            def: def,
            difficulty: 1.0,
            seed: _cfg.seed + 977 + run.minionsSpawned,
          ),
          side: 2 + _engine.extras.length,
        ),
      );
    }
  }

  /// The lockstep match died (stall timeout, peer left, socket closed):
  /// leave back to the lobby, which reads the reason off the driver.
  void _onPvpAbort(String reason) {
    if (_ended || !mounted) return;
    _ended = true;
    // onAbort can fire inside the ticker callback; pop on the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  void _pauseFromKiosk() {
    if (!_paused && !_ended && mounted) {
      setState(() {
        _paused = true;
        _touch.releaseAll();
      });
    }
  }

  /// Manual pause from the pause button: the full menu. Never in PvP -
  /// the Nov 26 ruling gives PvP no pause menu at all.
  void _pauseManual() {
    if (_cfg.pvp) return;
    _pauseFromKiosk();
    if (_paused && mounted) setState(() => _pauseMenu = true);
  }

  void _resume() {
    appState.kiosk.noteActivity();
    setState(() {
      _paused = false;
      _pauseMenu = false;
      _acc = 0;
    });
  }

  /// Settings opens on top of the paused fight and returns here; the
  /// fight stays paused underneath. Reuses the real SettingsScreen.
  void _openSettings() {
    appState.kiosk.noteActivity();
    Navigator.of(context).push(
      brawlerRoute<void>(Routes.settings, (_) => const SettingsScreen()),
    );
  }

  /// Move List opens the existing how-to-play card on top of the paused
  /// fight and returns here.
  void _openMoveList() {
    appState.kiosk.noteActivity();
    Navigator.of(context).push(
      brawlerRoute<void>(
        Routes.howToPlay,
        (_) => HowToPlayScreen(sign: _localFighter.def.sign),
      ),
    );
  }

  /// Quit pops the fight with no outcome. Every flow (arcade / quick /
  /// survive) reads a null outcome as "quit cleanly": no loss is recorded,
  /// no match is shared, the backdrop drops and the title shows.
  void _quitToTitle() {
    appState.kiosk.noteActivity();
    Navigator.of(context).pop();
  }

  void _onTick(Duration elapsed) {
    final dt = elapsed - _last;
    _last = elapsed;
    if (_paused || !mounted) return;
    _acc += dt.inMicroseconds;
    var steps = 0;
    while (_acc >= _stepMicros && steps < 5) {
      if (_shakeFrames > 0) _shakeFrames--;
      if (_cfg.pvp) {
        // Lockstep: sample + send the local intent, step only when both
        // sides' inputs for a frame exist. HitFeel is skipped — steps are
        // paced by the peer and both phones must step identically.
        final stepped = _cfg.lockstep!.pump(
          () => _engine.input1!.poll(_engine.snapshot),
        );
        if (stepped > 0) _afterStep();
      } else if (_feel.shouldTick()) {
        // Hit-stop / KO slow-mo: some display steps don't run the engine (see HitFeel).
        _engine.tick();
        _afterStep();
      }
      _acc -= _stepMicros;
      steps++;
    }
    if (steps == 5) _acc = 0; // fell behind (debugger, slow phone): drop time instead of spiralling
    if (steps > 0) setState(() {});
  }

  void _afterStep() {
    // One engine step: advance the stage loop with the fight, never with
    // wall clock. Lockstep only calls this when a step actually ran, so
    // both PvP sides advance the same frames.
    _stageStep++;
    for (var s = 0; s < 2; s++) {
      if (_flash[s] > 0) _flash[s]--;
      if (_sparkFrames[s] > 0) _sparkFrames[s]--;
      // A special activating raises its name banner in its element colour.
      final cur = _engine.fighter(s).activeSpecial;
      if (cur.isNotEmpty && cur != _lastSpecial[s]) {
        final def = Specials.byId(cur);
        _bannerText = def.name.toUpperCase();
        _bannerColor = Color(Specials.colorOf(def.element));
        _bannerFrames = 50;
      }
      _lastSpecial[s] = cur;
    }
    if (_bannerFrames > 0) _bannerFrames--;
    for (final fx in _engine.fx) {
      if (fx.defender >= 0 && fx.defender < 2) {
        _flash[fx.defender] = fx.blocked ? 3 : 6;
        // Basic hits spark in the attacker's element tint (S4).
        if (!fx.special && !fx.blocked && !fx.throwHit && !fx.throwTech) {
          _sparkFrames[fx.defender] = 5;
          _sparkColors[fx.defender] = Color(
            Specials.colorOf(_engine.fighter(1 - fx.defender).def.element),
          );
        }
    }
      if (fx.heavy || fx.special || fx.ko || fx.guardBreak) {
        _shakeFrames = 7; // ~120 ms
    }
    }
    _feel.onFx(_engine.fx);
    _spawnEndlessMinions();
    if (!_cfg.attract) _playSounds();
    final events = _engine.drainEvents();
    // PvP events are drained and dropped: no in-match node dispatch.
    // At a clean end the lobby exchanges the dual-signed S3 result
    // envelope and stores/shares that instead (lib/net/pvp_result.dart).
    if (!_cfg.attract && !_cfg.pvp) {
      for (final e in events) {
        if (e.type == 'FIGHTER_ROUND_END') {
          if (_engine.results.isNotEmpty) {
            _cfg.run?.onRound(_engine.results.last);
            _cfg.survive?.onRound(_engine.results.last);
        }
          omniNode.dispatchEvent(e.type, e.payload);
        } else if (e.type == 'FIGHTER_MATCH_END') {
          // Saved on this phone; also POSTed once to Omni Node when sharing is on (lib/net/match_share.dart).
          appState.matchShare.shareMatch(
            e.payload,
            score: _cfg.run?.liveScore ?? _cfg.survive?.liveScore,
          );
        } else {
          omniNode.dispatchEvent(e.type, e.payload);
        }
      }
    }
    if (_engine.isOver && !_ended) {
      _ended = true;
      Future.delayed(const Duration(milliseconds: 1600), _finish);
    }
  }

  /// At most one of each sound per frame; light / heavy / block / KO split in HitFeel.soundsFor.
  void _playSounds() {
    for (final k in HitFeel.soundsFor(_engine.fx)) {
      sfx.play(k);
    }
  }

  void _finish() {
    if (!mounted) return;
    if (_cfg.attract) {
      // Attract loop: next CPU pair.
      _attractRound++;
      final pair = omniMindOpponents.attractPair(
        _cfg.seed + _attractRound * 13,
      );
      setState(() {
        _cfg = FightConfig(
          p1: pair[0],
          p2: pair[1],
          seed: _cfg.seed + _attractRound,
          mode: 'attract',
          difficulty: 0.6,
        );
        _engine = _newEngine(_cfg);
        _loadSprites(_cfg);
    _loadStage(_cfg);
        _feel.reset();
        _ended = false;
      });
      return;
    }
    Navigator.of(context).pop(
      FightOutcome(
        playerWon: _engine.matchWinner == _cfg.localSide,
        summary: _engine.summary(),
        playerHp: _localFighter.hp,
        playerMaxHp: _localFighter.maxHp,
      ),
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final label = event.logicalKey.keyLabel.toLowerCase();
    bool mine = false;
    if (event is KeyDownEvent) {
      mine = _keys.keyDown(label);
    } else if (event is KeyUpEvent) {
      mine = _keys.keyUp(label);
    } else if (event is KeyRepeatEvent) {
      mine = KeyboardInput.keymap.containsKey(label);
    }
    if (mine) appState.kiosk.noteActivity();
    return mine ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final shake = _shakeFrames > 0
        ? Offset(
            (_fxRng.nextDouble() * 2 - 1) * 3,
            (_fxRng.nextDouble() * 2 - 1) * 3,
          )
        : Offset.zero;
    return PopScope(
      canPop: !appState.kioskOn || _cfg.attract,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _onKey,
          child: SafeArea(
            child: LayoutBuilder(
              builder: (context, c) {
                final compact = c.maxHeight < 420;
                return Stack(
                  children: [
                    Positioned.fill(
                      child: CustomPaint(
                        painter: ArenaPainter(
                          engine: _engine,
                          flash: _flash,
                          shake: shake,
                          spriteImages: _spriteImages,
                          stageImage: _stageImage,
                          stageFrames: _stageFrames,
                          stageStep: _stageStep,
                          sparkFrames: _sparkFrames,
                          sparkColors: _sparkColors,
                        ),
                      ),
                    ),
                    Positioned(
                      left: 8,
                      right: 8,
                      top: 4,
                      child: _Hud(
                          engine: _engine,
                          run: _cfg.run,
                          survive: _cfg.survive,
                          endless: _cfg.endless,
                          coop: _cfg.coop,
                        ),
                    ),
                    if (_bannerFrames > 0)
                      Positioned(
                        left: 0,
                        right: 0,
                        top: 118,
                        child: Center(
                          child: Text(
                            _bannerText,
                            style: TextStyle(
                              color: _bannerColor,
                              fontSize: 27,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 3,
                              shadows: const [
                                Shadow(color: Colors.black87, blurRadius: 6),
                              ],
                            ),
                          ),
                        ),
                      ),
                    if (!_cfg.attract && _engine.p1.combo >= 2)
                      Positioned(
                        left: 16,
                        top: 76,
                        child: Text(
                          '${_engine.p1.combo} HITS',
                          style: const TextStyle(
                            color: Color(0xFFFFD54F),
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                            shadows: [
                              Shadow(color: Colors.black87, blurRadius: 4),
                            ],
                          ),
                        ),
                      ),
                    if (!_cfg.attract && _engine.p2.combo >= 2)
                      Positioned(
                        right: 16,
                        top: 76,
                        child: Text(
                          '${_engine.p2.combo} HITS',
                          style: const TextStyle(
                            color: Color(0xFFFFD54F),
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                            shadows: [
                              Shadow(color: Colors.black87, blurRadius: 4),
                            ],
                          ),
                        ),
                      ),
                    if (!_cfg.attract)
                      Positioned(
                        left: 8,
                        right: 8,
                        bottom: 8,
                        child: FightTouchPad(
                          input: _touch,
                          compact: compact,
                          specialReady: _localFighter.meter >= Moves.meterMax,
                        ),
                      ),
                    if (_engine.phase == MatchPhase.intro && !_cfg.attract)
                      _Banner(text: 'ROUND ${_engine.round}'),
                    if ((_engine.phase == MatchPhase.roundOver ||
                            _engine.phase == MatchPhase.matchOver) &&
                        !_feel.holdingKo)
                      _Banner(text: _roundText()),
                    if (_cfg.attract) const _AttractOverlay(),
                    if (_paused && _pauseMenu)
                      _PauseMenu(
                        onResume: _resume,
                        onSettings: _openSettings,
                        onMoveList: _openMoveList,
                        onQuit: _quitToTitle,
                      ),
                    if (_paused && !_pauseMenu)
                      _PauseOverlay(onResume: _resume),
                    if (_cfg.pvp && _cfg.lockstep!.stalled)
                      const _Banner(text: 'Waiting for opponent…'),
                    if (!_cfg.attract && !_cfg.pvp && !appState.kioskOn)
                      Positioned(
                        top: 40,
                        right: 4,
                        child: IconButton(
                          tooltip: 'Pause',
                          icon: const Icon(
                            Icons.pause_circle,
                            color: Colors.white54,
                          ),
                          onPressed: _pauseManual,
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  String _roundText() {
    if (_engine.phase == MatchPhase.matchOver || _engine.isOver) {
      final w = _engine.matchWinner;
      if (w == null) return 'DRAW';
      if (_cfg.attract) {
        return '${_engine.fighter(w).def.name.toUpperCase()} WINS';
    }
      return w == _cfg.localSide ? 'YOU WIN!' : 'YOU LOSE';
    }
    final r = _engine.results.isEmpty ? null : _engine.results.last;
    if (r == null) return '';
    if (r.winner == null) return 'DRAW ROUND';
    final ko = r.ko ? 'K.O.' : 'TIME';
    return r.perfect ? '$ko  PERFECT!' : ko;
  }
}

class _Hud extends StatelessWidget {
  final MatchEngine engine;
  final ArcadeRun? run;
  final SurviveRun? survive;
  final EndlessRun? endless;
  final CoopRun? coop;
  const _Hud({required this.engine, this.run, this.survive, this.endless, this.coop});

  @override
  Widget build(BuildContext context) {
    final snap = engine.snapshot;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _SideBars(
                f: engine.p1,
                wins: engine.wins[0],
                mirror: false,
              ),
            ),
            const SizedBox(width: 6),
            Container(
              width: 52,
              padding: const EdgeInsets.symmetric(vertical: 2),
              decoration: BoxDecoration(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: BrawlerColors.cyan.withValues(alpha: 0.6),
                ),
              ),
              child: Text(
                // Endless has no round timer: the wave ends on KO, not time.
                endless != null ? '\u221e' : '${snap.secondsLeft}',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: _SideBars(
                f: engine.p2,
                wins: engine.wins[1],
                mirror: true,
              ),
            ),
          ],
        ),
        if (run != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              'SCORE ${run!.liveScore}   FIGHT ${run!.reached}/${run!.length}',
              style: const TextStyle(
                color: BrawlerColors.gold,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          )
        else if (survive != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              'SURVIVE  STAGE ${survive!.stageNumber}   BEST ${appState.surviveBest}',
              style: const TextStyle(
                color: BrawlerColors.gold,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          )
        else if (endless != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              'ENDLESS  WAVE ${endless!.wave}'
              '${_partnerHud(coop)}',
              style: const TextStyle(
                color: BrawlerColors.gold,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
      ],
    );
  }
}

/// The 2P co-op partner's status on the endless HUD line. Empty for 1P.
String _partnerHud(CoopRun? coop) {
  if (coop == null) return '';
  if (coop.partnerGone) return '   PARTNER NOT LINKED';
  if (coop.partnerDown) return '   PARTNER DOWN';
  return '   PARTNER WAVE ${coop.partnerWave}';
}

class _SideBars extends StatelessWidget {
  final FighterState f;
  final int wins;
  final bool mirror;
  const _SideBars({required this.f, required this.wins, required this.mirror});

  Widget _bar(double frac, Color color, double h) => ClipRRect(
    borderRadius: BorderRadius.circular(3),
    child: SizedBox(
      height: h,
      child: LinearProgressIndicator(
        value: frac.clamp(0.0, 1.0),
        backgroundColor: Colors.white12,
        valueColor: AlwaysStoppedAnimation(color),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final hpFrac = f.hpFraction;
    final hpColor = hpFrac > 0.5
        ? Colors.greenAccent
        : (hpFrac > 0.25 ? Colors.amber : BrawlerColors.red);
    final pips = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < MatchEngine.winsNeeded; i++)
          Container(
            width: 9,
            height: 9,
            margin: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: i < wins ? BrawlerColors.gold : Colors.transparent,
              border: Border.all(color: BrawlerColors.gold),
            ),
          ),
      ],
    );
    final name = Flexible(
      child: Text(
        f.def.name,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
    return Column(
      crossAxisAlignment: mirror
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: mirror
              ? MainAxisAlignment.end
              : MainAxisAlignment.start,
          children: mirror
              ? [pips, const SizedBox(width: 4), name]
              : [name, const SizedBox(width: 4), pips],
        ),
        const SizedBox(height: 2),
        Transform.flip(flipX: mirror, child: _bar(hpFrac, hpColor, 10)),
        const SizedBox(height: 2),
        Transform.flip(
          flipX: mirror,
          child: _bar(
            f.meter / 100.0,
            f.meter >= 100 ? BrawlerColors.gold : BrawlerColors.cyan,
            5,
          ),
        ),
      ],
    );
  }
}

/// In-fight touch controls (Nov 28, 2026 — Kiro's post-playtest button fix).
/// Left: Block and Throw sit over the directional stick. Right: the four basic
/// attacks stay in their 2x2 (HP HK / LP LK) at exactly the spot they held
/// before (the old B / T / S row under them is kept as empty space, so the 2x2
/// does not move), and SPECIAL sits over the attacks, shown only while the
/// local fighter's meter is full. The engine already refuses a special below
/// a full meter, so hiding the button changes what the player sees, not the
/// rules. Each pad is >= 56 dp; the stick is a 168 dp circle (144 dp on short
/// screens) with a 64 dp thumb.
@visibleForTesting
class FightTouchPad extends StatelessWidget {
  final TouchInput input;
  final bool compact;

  /// True while the local fighter's meter is full: shows SPECIAL.
  final bool specialReady;
  const FightTouchPad({
    super.key,
    required this.input,
    required this.compact,
    required this.specialReady,
  });

  static const double padSize = 56;
  static const double gap = 6;

  @override
  Widget build(BuildContext context) {
    const s = padSize;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _Pad(
                  key: const ValueKey('pad-block'),
                  label: 'B',
                  flag: FighterIntent.block,
                  input: input,
                  size: s,
                  color: Colors.blueGrey,
                ),
                const SizedBox(width: gap),
                _Pad(
                  key: const ValueKey('pad-throw'),
                  label: 'T',
                  flag: FighterIntent.throwBtn,
                  input: input,
                  size: s,
                  color: Colors.purple,
                ),
              ],
            ),
            const SizedBox(height: gap),
            _DpadStick(input: input, size: compact ? 144 : 168),
          ],
        ),
        const Spacer(),
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (specialReady) ...[
              SpecialPad(
                key: const ValueKey('pad-special'),
                input: input,
                width: s * 2 + gap,
                height: s,
              ),
              const SizedBox(height: gap),
            ],
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _Pad(
                  key: const ValueKey('pad-hp'),
                  label: 'HP',
                  flag: FighterIntent.hp,
                  input: input,
                  size: s,
                  color: BrawlerColors.cyan,
                ),
                const SizedBox(width: gap),
                _Pad(
                  key: const ValueKey('pad-hk'),
                  label: 'HK',
                  flag: FighterIntent.hk,
                  input: input,
                  size: s,
                  color: BrawlerColors.red,
                ),
              ],
            ),
            const SizedBox(height: gap),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _Pad(
                  key: const ValueKey('pad-lp'),
                  label: 'LP',
                  flag: FighterIntent.lp,
                  input: input,
                  size: s,
                  color: Colors.tealAccent,
                ),
                const SizedBox(width: gap),
                _Pad(
                  key: const ValueKey('pad-lk'),
                  label: 'LK',
                  flag: FighterIntent.lk,
                  input: input,
                  size: s,
                  color: Colors.orange,
                ),
              ],
            ),
            // Where the old B / T / S row was: kept empty so HP HK / LP LK
            // stay exactly where they were.
            const SizedBox(height: gap + s),
          ],
        ),
      ],
    );
  }
}

/// The SPECIAL button: appears only on a full meter. It pops in with an
/// elastic scale and a haptic bump, then pulses a gold glow, spins a sweep
/// ring around its edge, orbits sparks, and runs a shimmer across the word
/// SPECIAL. Pressing it sends FighterIntent.special through TouchInput like
/// every other pad; if it vanishes while held (meter spent), dispose releases
/// the flag.
@visibleForTesting
class SpecialPad extends StatefulWidget {
  final TouchInput input;
  final double width;
  final double height;
  const SpecialPad({
    super.key,
    required this.input,
    required this.width,
    required this.height,
  });

  @override
  State<SpecialPad> createState() => _SpecialPadState();
}

class _SpecialPadState extends State<SpecialPad>
    with TickerProviderStateMixin {
  bool _down = false;
  late final AnimationController _loop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat();
  late final AnimationController _enter = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  )..forward();
  late final Animation<double> _enterScale = CurvedAnimation(
    parent: _enter,
    curve: Curves.elasticOut,
  );

  @override
  void initState() {
    super.initState();
    HapticFeedback.heavyImpact();
  }

  void _set(bool down) {
    // The pad can vanish mid-press (meter spent); a late pointer-up must not
    // touch a disposed state. dispose() already released the bit.
    if (!mounted || down == _down) return;
    setState(() => _down = down);
    if (down) {
      widget.input.press(FighterIntent.special);
    } else {
      widget.input.release(FighterIntent.special);
    }
  }

  @override
  void dispose() {
    if (_down) widget.input.release(FighterIntent.special);
    _loop.dispose();
    _enter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedBuilder(
        animation: Listenable.merge([_loop, _enter]),
        builder: (context, _) {
          final t = _loop.value;
          final pulse = 0.5 + 0.5 * sin(t * 2 * pi * 2);
          final scale = (0.4 + 0.6 * _enterScale.value) * (_down ? 0.94 : 1.0);
          return Transform.scale(
            scale: scale,
            child: SizedBox(
              width: widget.width,
              height: widget.height,
              child: CustomPaint(
                painter: _SpecialFxPainter(t: t, pulse: pulse, down: _down),
                child: Center(
                  child: ShaderMask(
                    blendMode: BlendMode.srcIn,
                    shaderCallback: (rect) => LinearGradient(
                      begin: Alignment(-1.0 + 3.0 * t - 1.0, 0),
                      end: Alignment(-1.0 + 3.0 * t, 0),
                      colors: const [
                        Colors.white,
                        Color(0xFFFFF59D),
                        Colors.white,
                      ],
                      stops: const [0.0, 0.5, 1.0],
                      tileMode: TileMode.clamp,
                    ).createShader(rect),
                    child: const FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: 6),
                        child: Text(
                          'SPECIAL',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 2,
                            shadows: [
                              Shadow(color: Color(0xFFFF6F00), blurRadius: 8),
                              Shadow(color: Colors.black87, blurRadius: 3),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Glow, gradient fill, spinning sweep ring and orbiting sparks for SPECIAL.
class _SpecialFxPainter extends CustomPainter {
  final double t;
  final double pulse;
  final bool down;
  const _SpecialFxPainter({
    required this.t,
    required this.pulse,
    required this.down,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final r = Radius.circular(size.height / 2);
    final pill = RRect.fromRectAndRadius(rect, r);

    // Pulsing outer glow.
    canvas.drawRRect(
      pill.inflate(3 + 5 * pulse),
      Paint()
        ..color = BrawlerColors.gold.withValues(alpha: 0.25 + 0.35 * pulse)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 8 + 8 * pulse),
    );

    // Hot gradient fill, brighter while held.
    canvas.drawRRect(
      pill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            const Color(0xFFFFE082).withValues(alpha: down ? 0.95 : 0.75),
            const Color(0xFFFF8F00).withValues(alpha: down ? 0.95 : 0.8),
            const Color(0xFFD84315).withValues(alpha: down ? 0.95 : 0.8),
          ],
        ).createShader(rect),
    );

    // Spinning sweep ring around the edge.
    canvas.drawRRect(
      pill.deflate(1.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..shader = SweepGradient(
          transform: GradientRotation(t * 2 * pi),
          colors: const [
            Colors.white,
            BrawlerColors.gold,
            Color(0xFFFF6F00),
            BrawlerColors.gold,
            Colors.white,
          ],
        ).createShader(rect),
    );

    // Sparks orbiting the pill.
    final c = rect.center;
    final rx = size.width / 2 + 4;
    final ry = size.height / 2 + 4;
    const sparks = 6;
    for (var i = 0; i < sparks; i++) {
      final a = (t + i / sparks) * 2 * pi;
      final p = Offset(c.dx + rx * cos(a), c.dy + ry * sin(a));
      final flicker = 0.5 + 0.5 * sin((t * 6 + i) * 2 * pi);
      canvas.drawCircle(
        p,
        1.6 + 1.6 * flicker,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.5 + 0.5 * flicker)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.5),
      );
    }
  }

  @override
  bool shouldRepaint(_SpecialFxPainter old) =>
      old.t != t || old.pulse != pulse || old.down != down;
}

/// Directional pad: a digital analog stick for movement (Nov 25, 2026 — Kiro's
/// v0.3.3 feedback: "needs directional pad instead of seperate buttons. like a
/// digital analog stick for movement"). Drag the thumb from centre; the drag maps
/// through TouchStick to the same discrete FighterIntent bits the four arrow
/// buttons used to send (left / right / up = jump / down = crouch, diagonals
/// included), pressed/released through TouchInput as the drag crosses the dead
/// zone. Releasing the thumb springs it back to centre and releases every
/// direction. The attack buttons are untouched.
class _DpadStick extends StatefulWidget {
  final TouchInput input;

  /// Outer diameter of the stick zone.
  final double size;

  /// Diameter of the thumb knob.
  static const double knobSize = 64;

  const _DpadStick({required this.input, this.size = 168});

  @override
  State<_DpadStick> createState() => _DpadStickState();
}

class _DpadStickState extends State<_DpadStick> {
  /// Thumb offset from centre, in px, clamped to [_travel].
  Offset _thumb = Offset.zero;

  /// Direction flags currently pressed through [TouchInput].
  int _bits = 0;

  double get _travel => widget.size / 2 - _DpadStick.knobSize / 2;

  void _applyBits(int bits) {
    for (final flag in TouchStick.directionFlags) {
      final was = _bits & flag != 0;
      final isNow = bits & flag != 0;
      if (isNow && !was) widget.input.press(flag);
      if (!isNow && was) widget.input.release(flag);
    }
    _bits = bits;
  }

  void _onDrag(Offset local) {
    final centre = Offset(widget.size / 2, widget.size / 2);
    var offset = local - centre;
    if (offset.distance > _travel) {
      offset = offset / offset.distance * _travel;
    }
    final bits = TouchStick.bitsFor(offset.dx / _travel, offset.dy / _travel);
    setState(() => _thumb = offset);
    _applyBits(bits);
  }

  void _onEnd() {
    setState(() => _thumb = Offset.zero);
    _applyBits(0);
  }

  Offset _local(Offset global) {
    final box = context.findRenderObject() as RenderBox;
    return box.globalToLocal(global);
  }

  @override
  void dispose() {
    _applyBits(0);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final knobCentre = Offset(
      widget.size / 2 + _thumb.dx,
      widget.size / 2 + _thumb.dy,
    );
    return GestureDetector(
      onPanStart: (details) => _onDrag(_local(details.globalPosition)),
      onPanUpdate: (details) => _onDrag(_local(details.globalPosition)),
      onPanEnd: (_) => _onEnd(),
      onPanCancel: _onEnd,
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: Stack(
          children: [
            Container(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(alpha: 0.10),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.45),
                  width: 2,
                ),
              ),
            ),
            const Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  '▲',
                  style: TextStyle(color: Colors.white54, fontSize: 18),
                ),
              ),
            ),
            const Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: EdgeInsets.only(bottom: 6),
                child: Text(
                  '▼',
                  style: TextStyle(color: Colors.white54, fontSize: 18),
                ),
              ),
            ),
            const Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: EdgeInsets.only(left: 8),
                child: Text(
                  '◀',
                  style: TextStyle(color: Colors.white54, fontSize: 18),
                ),
              ),
            ),
            const Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: EdgeInsets.only(right: 8),
                child: Text(
                  '▶',
                  style: TextStyle(color: Colors.white54, fontSize: 18),
                ),
              ),
            ),
            Positioned(
              left: knobCentre.dx - _DpadStick.knobSize / 2,
              top: knobCentre.dy - _DpadStick.knobSize / 2,
              child: Container(
                width: _DpadStick.knobSize,
                height: _DpadStick.knobSize,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(
                    alpha: _bits == 0 ? 0.22 : 0.55,
                  ),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.8),
                    width: 2,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Pad extends StatefulWidget {
  final String label;
  final int flag;
  final TouchInput input;
  final double size;
  final Color color;
  const _Pad({
    super.key,
    required this.label,
    required this.flag,
    required this.input,
    required this.size,
    this.color = Colors.white,
  });

  @override
  State<_Pad> createState() => _PadState();
}

class _PadState extends State<_Pad> {
  bool _down = false;

  void _set(bool down) {
    if (down == _down) return;
    setState(() => _down = down);
    if (down) {
      widget.input.press(widget.flag);
    } else {
      widget.input.release(widget.flag);
    }
  }

  @override
  void dispose() {
    if (_down) widget.input.release(widget.flag);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: Container(
        width: widget.size,
        height: widget.size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: widget.color.withValues(alpha: _down ? 0.55 : 0.22),
          border: Border.all(
            color: widget.color.withValues(alpha: 0.8),
            width: 2,
          ),
        ),
        child: Text(
          widget.label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 20,
            fontWeight: FontWeight.w900,
          ),
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  final String text;
  const _Banner({required this.text});

  @override
  Widget build(BuildContext context) {
    if (text.isEmpty) return const SizedBox.shrink();
    return Center(
      child: IgnorePointer(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            text,
            style: const TextStyle(
              color: BrawlerColors.gold,
              fontSize: 40,
              fontWeight: FontWeight.w900,
              letterSpacing: 3,
              shadows: [Shadow(blurRadius: 8, color: Colors.black)],
            ),
          ),
        ),
      ),
    );
  }
}

/// "TAP TO PLAY" over the CPU-vs-CPU loop. Any tap leaves it.
class _AttractOverlay extends StatefulWidget {
  const _AttractOverlay();

  @override
  State<_AttractOverlay> createState() => _AttractOverlayState();
}

class _AttractOverlayState extends State<_AttractOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _blink = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _blink.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => Navigator.of(context).maybePop(),
        child: Align(
          alignment: const Alignment(0, 0.6),
          child: FadeTransition(
            opacity: _blink,
            child: const Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'OMNIBRAWLER',
                  style: TextStyle(
                    color: BrawlerColors.cyan,
                    fontSize: 26,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                Text(
                  'TAP TO PLAY',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 4,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The pause menu (all non-PvP modes): Resume, Settings, Move List, Quit.
/// The fight stays paused underneath; Settings / Move List open on top and
/// return here. Taps on empty space do nothing — only the buttons act — so
/// the touch pad underneath never gets a stray input while paused.
class _PauseMenu extends StatelessWidget {
  final VoidCallback onResume;
  final VoidCallback onSettings;
  final VoidCallback onMoveList;
  final VoidCallback onQuit;
  const _PauseMenu({
    required this.onResume,
    required this.onSettings,
    required this.onMoveList,
    required this.onQuit,
  });

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {},
        child: Container(
          color: Colors.black87,
          alignment: Alignment.center,
          child: SingleChildScrollView(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'PAUSED',
                      style: TextStyle(
                        color: BrawlerColors.gold,
                        fontSize: 32,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 16),
                    BigButton(
                      'RESUME',
                      icon: Icons.play_arrow,
                      onPressed: onResume,
                    ),
                    BigButton(
                      'SETTINGS',
                      icon: Icons.settings,
                      color: BrawlerColors.panel,
                      textColor: Colors.white,
                      onPressed: onSettings,
                    ),
                    BigButton(
                      'MOVE LIST',
                      icon: Icons.list_alt,
                      color: BrawlerColors.panel,
                      textColor: Colors.white,
                      onPressed: onMoveList,
                    ),
                    BigButton(
                      'QUIT',
                      icon: Icons.exit_to_app,
                      color: BrawlerColors.panel,
                      textColor: BrawlerColors.red,
                      onPressed: onQuit,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PauseOverlay extends StatelessWidget {
  final VoidCallback onResume;
  const _PauseOverlay({required this.onResume});

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onResume,
        child: Container(
          color: Colors.black87,
          alignment: Alignment.center,
          child: const FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'PAUSED',
                  style: TextStyle(
                    color: BrawlerColors.gold,
                    fontSize: 32,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                SizedBox(height: 8),
                Text(
                  'Tap to keep playing',
                  style: TextStyle(color: Colors.white, fontSize: 16),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
