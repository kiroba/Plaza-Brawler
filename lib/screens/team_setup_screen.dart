// 2v2 setup screens (spec v0.2 §5, §9): mode select with the 2v1 Finish
// toggle, and the 3-second team confirm with the setting badge.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../game/team_match.dart';
import 'brawler_ui.dart';

/// What mode select returns.
class TeamModeChoice {
  /// '1v1' or '2v2'.
  final String mode;

  /// 2v1 Finish (D3): OFF by default.
  final bool twoVOneFinish;

  const TeamModeChoice({required this.mode, this.twoVOneFinish = false});
}

/// Mode select: pick 1v1 (existing) or 2v2 Four-Fighter. Default highlight
/// is the last mode played. The 2v1 Finish toggle sits on this same screen.
class TeamModeSelectScreen extends StatefulWidget {
  final String lastMode;
  const TeamModeSelectScreen({super.key, this.lastMode = '1v1'});

  @override
  State<TeamModeSelectScreen> createState() => _TeamModeSelectScreenState();
}

class _TeamModeSelectScreenState extends State<TeamModeSelectScreen> {
  late String _mode;
  bool _twoVOneFinish = false;

  @override
  void initState() {
    super.initState();
    _mode = widget.lastMode;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: const Text('QUICK FIGHT'),
        centerTitle: true,
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                Row(
                  children: [
                    Expanded(
                      child: _ModeCard(
                        label: '1v1',
                        sub: 'Classic duel',
                        selected: _mode == '1v1',
                        onTap: () => setState(() => _mode = '1v1'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _ModeCard(
                        label: '2v2',
                        sub: 'Four-Fighter\nlinked duels',
                        selected: _mode == '2v2',
                        onTap: () => setState(() => _mode = '2v2'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                // 2v1 Finish (D3): an ON/OFF toggle on the 2v2 mode-select
                // screen, OFF by default. Only shown for 2v2.
                if (_mode == '2v2')
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white10,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: BrawlerColors.cyan),
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: SwitchListTile(
                        title: const Text(
                          '2v1 Finish',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        subtitle: const Text(
                          'When your duel ends first, you join your partner’s ring at the health you ended with. OFF means you only spectate.',
                          style: TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                          ),
                        ),
                        value: _twoVOneFinish,
                        activeThumbColor: BrawlerColors.cyan,
                        onChanged: (v) => setState(() => _twoVOneFinish = v),
                      ),
                    ),
                  ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(
                    TeamModeChoice(
                      mode: _mode,
                      twoVOneFinish: _twoVOneFinish,
                    ),
                  ),
                  child: Text(_mode == '2v2' ? 'FIND 2v2 MATCH' : 'FIND 1v1 MATCH'),
                ),
                if (_mode == '2v2')
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(
                      TeamModeChoice(
                        mode: '2v2-qr',
                        twoVOneFinish: _twoVOneFinish,
                      ),
                    ),
                    child: const Text('HOST A 2v2 MATCH BY QR INSTEAD'),
                  ),
              ],
            ),
          ),
        ),
        ),
      ),
    );
  }
}

class _ModeCard extends StatelessWidget {
  final String label;
  final String sub;
  final bool selected;
  final VoidCallback onTap;
  const _ModeCard({
    required this.label,
    required this.sub,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 8),
        decoration: BoxDecoration(
          color: selected ? BrawlerColors.cyan.withValues(alpha: 0.2) : Colors.white10,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? BrawlerColors.cyan : Colors.white24,
            width: selected ? 2 : 1,
          ),
        ),
        child: Column(
          children: [
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 28,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              sub,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

/// Team confirm: all four names and fighters on one screen for 3 seconds,
/// with a clear badge — "2v1 Finish: ON" or "2v1 Finish: OFF". No ready-up
/// tap required. The setting cannot be changed after this screen.
class TeamConfirmScreen extends StatefulWidget {
  final List<TeamSlot> slots;
  final bool twoVOneFinish;
  const TeamConfirmScreen({
    super.key,
    required this.slots,
    required this.twoVOneFinish,
  });

  @override
  State<TeamConfirmScreen> createState() => _TeamConfirmScreenState();
}

class _TeamConfirmScreenState extends State<TeamConfirmScreen> {
  int _secondsLeft = 3;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      setState(() => _secondsLeft--);
      if (_secondsLeft <= 0) {
        t.cancel();
        Navigator.of(context).pop(true);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final slots = widget.slots;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: widget.twoVOneFinish
                      ? BrawlerColors.gold.withValues(alpha: 0.25)
                      : Colors.white10,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: widget.twoVOneFinish
                        ? BrawlerColors.gold
                        : Colors.white38,
                  ),
                ),
                child: Text(
                  '2v1 Finish: ${widget.twoVOneFinish ? 'ON' : 'OFF'}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    fontSize: 16,
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _TeamColumn(
                    title: 'YOUR TEAM',
                    color: BrawlerColors.cyan,
                    fighters: [slots[0], slots[1]],
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 20),
                    child: Text(
                      'VS',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 28,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  _TeamColumn(
                    title: 'RIVALS',
                    color: BrawlerColors.red,
                    fighters: [slots[2], slots[3]],
                  ),
                ],
              ),
              const SizedBox(height: 24),
              Text(
                'Starting in $_secondsLeft…',
                style: const TextStyle(color: Colors.white70, fontSize: 16),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('START NOW'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TeamColumn extends StatelessWidget {
  final String title;
  final Color color;
  final List<TeamSlot> fighters;
  const _TeamColumn({
    required this.title,
    required this.color,
    required this.fighters,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            color: color,
            fontWeight: FontWeight.w900,
            fontSize: 14,
            letterSpacing: 2,
          ),
        ),
        const SizedBox(height: 8),
        for (final s in fighters)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      s.name,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                    ),
                    if (s.isBot)
                      const Padding(
                        padding: EdgeInsets.only(left: 6),
                        child: Text(
                          'BOT',
                          style: TextStyle(
                            color: Colors.amber,
                            fontWeight: FontWeight.w900,
                            fontSize: 11,
                          ),
                        ),
                      ),
                  ],
                ),
                Text(
                  s.def.name,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// The team result screen: both duel results, the team result, and the
/// three next steps — Rematch (same teams, if all stay), Quick Fight Again,
/// Leave. Pops 'rematch', 'again', or 'leave'.
class TeamResultScreen extends StatelessWidget {
  final TeamMatch match;
  const TeamResultScreen({super.key, required this.match});

  @override
  Widget build(BuildContext context) {
    final m = match;
    final winner = m.teamWinner;
    final title = winner == null
        ? 'DRAW'
        : winner == 0
        ? 'YOUR TEAM WINS!'
        : 'RIVALS WIN';
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: winner == null
                      ? Colors.white
                      : winner == 0
                      ? BrawlerColors.gold
                      : BrawlerColors.red,
                  fontSize: 30,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 16),
              _DuelResultLine(
                label: 'Duel A',
                winnerSlot: m.duelWinnerSlot(TeamDuel.a),
                match: m,
              ),
              _DuelResultLine(
                label: 'Duel B',
                winnerSlot: m.duelWinnerSlot(TeamDuel.b),
                match: m,
              ),
              const SizedBox(height: 8),
              Text(
                'Duel wins ${m.duelWins[0]} – ${m.duelWins[1]}'
                '${m.twoVOneJoined ? '  •  2v1 Finish decided it' : ''}',
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
              const SizedBox(height: 24),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop('rematch'),
                    child: const Text('REMATCH'),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop('again'),
                    child: const Text('QUICK FIGHT AGAIN'),
                  ),
                  const SizedBox(width: 10),
                  OutlinedButton(
                    onPressed: () => Navigator.of(context).pop('leave'),
                    child: const Text('LEAVE'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DuelResultLine extends StatelessWidget {
  final String label;
  final int? winnerSlot;
  final TeamMatch match;
  const _DuelResultLine({
    required this.label,
    required this.winnerSlot,
    required this.match,
  });

  @override
  Widget build(BuildContext context) {
    final text = winnerSlot == null
        ? '$label: draw'
        : '$label: ${match.slot(winnerSlot!).name} (${match.slot(winnerSlot!).def.name}) wins';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Text(
        text,
        style: const TextStyle(color: Colors.white, fontSize: 15),
      ),
    );
  }
}
