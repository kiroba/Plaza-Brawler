// 2v2 fight screen (spec v0.2 §2, §3, §5, §11; Defensive Publication
// No. 5 §2–§4, §6). A thin view over [TeamMatch], stepped at a fixed
// 60 Hz from a Ticker — the same discipline as the 1v1 FighterScreen.
//
// Layout: your duel foreground, full-size; your partner's duel live on a
// raised background ring (~35% of the play area, dimmed and softened, so
// it never confuses your own fight); the top HUD carries the shared timer,
// both teams' health, and the one-line partner status strip. The fixed
// button layout is reused as-is from [FightTouchPad] — it does not move,
// resize, or gain buttons.
//
// When your duel ends first and 2v1 Finish is OFF you spectate your
// partner's duel full-screen. When it is ON and you win first, you join
// their ring at the health you ended with and the finished ring leaves
// the play view. The background ring runs at a reduced sync rate through
// [BackgroundSync]; a stall over 2 s shows "reconnecting" on the back
// ring only.
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../art/fighter_painter.dart';
import 'package:brawler_core/game/input.dart';
import 'package:brawler_core/game/match_engine.dart';
import 'package:brawler_core/game/moves.dart';
import '../game/team_match.dart';
import '../net/team_sync.dart';
import 'brawler_ui.dart';
import 'fighter_screen.dart';
import 'team_setup_screen.dart';

/// Everything a 2v2 fight needs. The flow builds the [TeamMatch] and
/// binds every slot's input before pushing this screen.
class TeamFightConfig {
  final TeamMatch match;

  /// The slot on this phone (0..3).
  final int localSlot;

  /// The local touch input (also feeds [FightTouchPad]).
  final TouchInput touch;

  /// The local keyboard input.
  final KeyboardInput keys;

  const TeamFightConfig({
    required this.match,
    required this.localSlot,
    required this.touch,
    required this.keys,
  });
}

/// What the fight screen pops with.
class TeamFightOutcome {
  /// 'rematch' | 'again' | 'leave'.
  final String next;
  final Map<String, dynamic> summary;
  const TeamFightOutcome({required this.next, required this.summary});
}

class TeamFightScreen extends StatefulWidget {
  final TeamFightConfig config;
  const TeamFightScreen({super.key, required this.config});

  @override
  State<TeamFightScreen> createState() => _TeamFightScreenState();
}

class _TeamFightScreenState extends State<TeamFightScreen>
    with SingleTickerProviderStateMixin {
  static const int _stepMicros = 1000000 ~/ MatchEngine.ticksPerSecond;

  /// Background snapshots are fed at 10 Hz (every 6th tick) — the
  /// reduced background rate (§6).
  static const int _bgSnapshotEvery = 6;

  late TeamMatch _match;
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  int _acc = 0;
  bool _paused = false;
  bool _ended = false;
  final List<int> _flash = [0, 0, 0];
  int _shakeFrames = 0;
  String _bannerText = '';
  int _bannerFrames = 0;
  final FocusNode _focus = FocusNode();
  final BackgroundSync _bgSync = BackgroundSync();
  int _ticksSinceBgSnapshot = 0;
  bool _announcedTwoVOne = false;

  TeamFightConfig get _cfg => widget.config;

  /// The duel engine rendered foreground right now.
  MatchEngine get _fgEngine {
    if (_match.twoVOneJoined) {
      // 2v1 reframe: the finished ring leaves the play view; the live
      // duel is full-size.
      return _match.duelOver(TeamDuel.a) ? _match.duelB : _match.duelA;
    }
    if (_match.spectating(_cfg.localSlot)) {
      // Spectating: the partner's duel goes full-screen.
      return _match.engine(_match.backgroundDuel(_cfg.localSlot));
    }
    return _match.engine(_match.foregroundDuel(_cfg.localSlot));
  }

  /// The duel engine on the background ring, or null when the ring is hidden.
  MatchEngine? get _bgEngine {
    if (_match.twoVOneJoined) return null;
    if (_match.spectating(_cfg.localSlot)) return null;
    return _match.engine(_match.backgroundDuel(_cfg.localSlot));
  }

  bool get _spectating => _match.spectating(_cfg.localSlot);

  @override
  void initState() {
    super.initState();
    _match = _cfg.match;
    _cfg.touch.onActivity = appState.kiosk.noteActivity;
    _ticker = createTicker(_onTick)..start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onTick(Duration elapsed) {
    final dt = elapsed - _last;
    _last = elapsed;
    if (_paused || !mounted) return;
    _acc += dt.inMicroseconds;
    var steps = 0;
    while (_acc >= _stepMicros && steps < 5) {
      _match.tick();
      _afterStep();
      _acc -= _stepMicros;
      steps++;
    }
    if (steps == 5) _acc = 0;
    if (steps > 0) setState(() {});
    if (_match.isOver && !_ended) {
      _ended = true;
      Future.delayed(const Duration(milliseconds: 1600), _finish);
    }
  }

  void _afterStep() {
    if (_shakeFrames > 0) _shakeFrames--;
    for (var s = 0; s < 3; s++) {
      if (_flash[s] > 0) _flash[s]--;
    }
    for (final fx in _fgEngine.fx) {
      if (fx.defender >= 0 && fx.defender < 3) {
        _flash[fx.defender] = fx.blocked ? 3 : 6;
      }
      if (fx.heavy || fx.special || fx.ko || fx.guardBreak) {
        _shakeFrames = 7;
      }
    }
    if (_bannerFrames > 0) _bannerFrames--;
    if (_match.twoVOneJoined && !_announcedTwoVOne) {
      _announcedTwoVOne = true;
      final joiner = _match.twoVOneJoinerSlot;
      final name = joiner == null
          ? 'Your partner'
          : _match.slot(joiner).name;
      _bannerText = '2v1 — $name joins the fight!';
      _bannerFrames = 180; // ~3 s
    }
    // Background ring: snapshot the background duel at the reduced rate.
    _ticksSinceBgSnapshot++;
    final bg = _bgEngine;
    if (bg != null && _ticksSinceBgSnapshot >= _bgSnapshotEvery) {
      _ticksSinceBgSnapshot = 0;
      _bgSync.receive(
        BackgroundDuelSnapshot(
          frame: bg.frame,
          hp0: bg.p1.hpFraction,
          hp1: bg.p2.hpFraction,
          x0: bg.p1.x,
          x1: bg.p2.x,
          allyHp: bg.ally?.hpFraction,
          allyX: bg.ally?.x,
          status: _match.partnerStatus(_cfg.localSlot),
          over: bg.results.isNotEmpty,
        ),
      );
    }
  }

  Future<void> _finish() async {
    if (!mounted) return;
    final next = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => TeamResultScreen(match: _match),
      ),
    );
    if (!mounted) return;
    Navigator.of(context).pop(
      TeamFightOutcome(
        next: next ?? 'leave',
        summary: _match.summary(),
      ),
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final label = event.logicalKey.keyLabel.toLowerCase();
    bool mine = false;
    if (event is KeyDownEvent) {
      mine = _cfg.keys.keyDown(label);
    } else if (event is KeyUpEvent) {
      mine = _cfg.keys.keyUp(label);
    } else if (event is KeyRepeatEvent) {
      mine = KeyboardInput.keymap.containsKey(label);
    }
    if (mine) appState.kiosk.noteActivity();
    return mine ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final fg = _fgEngine;
    final bg = _bgEngine;
    final shake = _shakeFrames > 0
        ? const Offset(3, 0)
        : Offset.zero;
    final localFighter = _match.fighterOf(_cfg.localSlot);
    return PopScope(
      canPop: true,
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
                final bgHeight = c.maxHeight * 0.32;
                return Stack(
                  children: [
                    // Foreground duel: full-size arena.
                    Positioned.fill(
                      child: CustomPaint(
                        painter: ArenaPainter(
                          engine: fg,
                          flash: _flash,
                          shake: shake,
                        ),
                      ),
                    ),
                    // Background ring: the partner's duel, live, dimmed
                    // and softened, raised above the foreground arena.
                    if (bg != null)
                      Positioned(
                        left: c.maxWidth * 0.10,
                        right: c.maxWidth * 0.10,
                        top: 62,
                        height: bgHeight,
                        child: Container(
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: BrawlerColors.cyan.withValues(
                                alpha: 0.5,
                              ),
                              width: 2,
                            ),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Stack(
                              children: [
                                Positioned.fill(
                                  child: Opacity(
                                    opacity: 0.8,
                                    child: ColorFiltered(
                                      colorFilter: const ColorFilter.matrix([
                                        0.75, 0.15, 0.15, 0, -12,
                                        0.15, 0.75, 0.15, 0, -12,
                                        0.15, 0.15, 0.75, 0, -12,
                                        0, 0, 0, 1, 0,
                                      ]),
                                      child: CustomPaint(
                                        painter: ArenaPainter(
                                          engine: bg,
                                          flash: const [0, 0, 0],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                if (_bgSync.stalled)
                                  const Positioned(
                                    right: 6,
                                    top: 4,
                                    child: Text(
                                      'reconnecting…',
                                      style: TextStyle(
                                        color: Colors.amber,
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    // Top HUD: shared timer, both teams, partner strip.
                    Positioned(
                      left: 8,
                      right: 8,
                      top: 4,
                      child: _TeamHud(
                        match: _match,
                        localSlot: _cfg.localSlot,
                        secondsLeft: fg.snapshot.secondsLeft,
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
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 22,
                              fontWeight: FontWeight.w900,
                              shadows: [
                                Shadow(color: Colors.black87, blurRadius: 6),
                              ],
                            ),
                          ),
                        ),
                      ),
                    if (_spectating)
                      const Positioned(
                        left: 0,
                        right: 0,
                        top: 150,
                        child: Center(
                          child: Text(
                            'SPECTATING — PARTNER’S DUEL',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 2,
                            ),
                          ),
                        ),
                      ),
                    if (!_spectating)
                      Positioned(
                        left: 8,
                        right: 8,
                        bottom: 8,
                        child: FightTouchPad(
                          input: _cfg.touch,
                          compact: compact,
                          specialReady:
                              localFighter.meter >= Moves.meterMax,
                        ),
                      ),
                    if (fg.phase == MatchPhase.intro)
                      _Banner(text: 'ROUND ${fg.round}'),
                    if ((fg.phase == MatchPhase.roundOver ||
                            fg.phase == MatchPhase.matchOver))
                      _Banner(text: _roundText(fg)),
                    Positioned(
                      top: 40,
                      right: 4,
                      child: IconButton(
                        tooltip: 'Pause',
                        icon: const Icon(
                          Icons.pause_circle,
                          color: Colors.white54,
                        ),
                        onPressed: () => setState(() {
                          _paused = true;
                          _cfg.touch.releaseAll();
                        }),
                      ),
                    ),
                    if (_paused)
                      _PauseOverlay(onResume: () {
                        appState.kiosk.noteActivity();
                        setState(() {
                          _paused = false;
                          _acc = 0;
                        });
                      }),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  String _roundText(MatchEngine engine) {
    if (engine.isOver) {
      final w = engine.matchWinner;
      if (w == null) return 'DRAW';
      return 'K.O.';
    }
    final r = engine.results.isEmpty ? null : engine.results.last;
    if (r == null) return '';
    return r.ko ? 'K.O.' : 'TIME';
  }
}

class _TeamHud extends StatelessWidget {
  final TeamMatch match;
  final int localSlot;
  final int secondsLeft;
  const _TeamHud({
    required this.match,
    required this.localSlot,
    required this.secondsLeft,
  });

  Widget _bar(double frac, Color color) => ClipRRect(
    borderRadius: BorderRadius.circular(3),
    child: SizedBox(
      height: 10,
      child: LinearProgressIndicator(
        value: frac.clamp(0.0, 1.0),
        backgroundColor: Colors.white12,
        valueColor: AlwaysStoppedAnimation(color),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final health = match.teamHealth;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'YOUR TEAM',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 2),
                  _bar(health[0] / 2, Colors.greenAccent),
                ],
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
                '$secondsLeft',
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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'RIVALS',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 2),
                  _bar(health[1] / 2, Colors.redAccent),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          match.partnerStatus(localSlot),
          style: const TextStyle(
            color: BrawlerColors.gold,
            fontSize: 12,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }
}

class _Banner extends StatelessWidget {
  final String text;
  const _Banner({required this.text});

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 0,
      right: 0,
      top: 90,
      child: Center(
        child: Text(
          text,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 26,
            fontWeight: FontWeight.w900,
            shadows: [Shadow(color: Colors.black87, blurRadius: 6)],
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
      child: Container(
        color: Colors.black87,
        child: Center(
          child: FilledButton(
            onPressed: onResume,
            child: const Text('RESUME'),
          ),
        ),
      ),
    );
  }
}
