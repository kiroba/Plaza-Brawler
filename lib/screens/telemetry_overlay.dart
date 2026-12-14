// TEMP DEBUG overlay (Dec 6, 2026) — OmniMind vs CpuBrain, live on the fight
// screen. Reads state only: it never changes fight behavior, the button
// layout, or balance, and it adds no daemon calls — it shows what the game
// already did (lib/game/telemetry.dart). The Node token is NEVER shown or
// logged here: presence only (yes/no).
//
// Toggleable from the fight screen (bug icon, top right). Delete this file
// plus the one wiring block in lib/screens/fighter_screen.dart
// (_telemetryOn, the toggle button, the Positioned overlay, the reset in
// _newEngine) to remove the whole overlay.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../game/match_engine.dart';
import '../game/telemetry.dart';
import '../net/omni_node.dart';
import '../npc/omnimind.dart';

class TelemetryOverlay extends StatefulWidget {
  final MatchEngine engine;

  /// CPU difficulty for the opponent brain (FightConfig.difficulty).
  final double difficulty;

  const TelemetryOverlay({
    super.key,
    required this.engine,
    required this.difficulty,
  });

  @override
  State<TelemetryOverlay> createState() => _TelemetryOverlayState();
}

class _TelemetryOverlayState extends State<TelemetryOverlay> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    // Refresh 4x a second while visible so new CPU decisions and the last
    // OmniMind call show up live. No polling of the daemon — this only
    // re-reads state the game already holds.
    _timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _clock(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:'
      '${t.minute.toString().padLeft(2, '0')}:'
      '${t.second.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final call = fightTelemetry.lastOmniMindCall;
    final decisions = fightTelemetry.cpuDecisions.reversed.toList();
    final lastOk = omniNode.omniMind.lastOk;
    return Container(
      width: 300,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.black87,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.amber, width: 1),
      ),
      child: DefaultTextStyle(
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontFamily: 'monospace',
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'TEMP DEBUG — OMNIMIND TELEMETRY',
              style: TextStyle(
                color: Colors.amber,
                fontWeight: FontWeight.w900,
                fontSize: 11,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '— OMNIMIND (opponent fighter) —',
              style: TextStyle(color: Colors.cyan, fontWeight: FontWeight.bold),
            ),
            Text('Node: ${omniNode.isConnected ? 'connected' : 'offline'}'),
            Text('Token: ${omniNode.token.isNotEmpty ? 'yes' : 'no'}'),
            Text('lastOk: ${lastOk == null ? '—' : '$lastOk'}'),
            Text(
              call == null
                  ? 'Last call: none yet'
                  : 'Last call: ${call.sign}/${call.seed} · '
                        '${call.latencyMs}ms · ${call.outcome}',
            ),
            Text(
              'Opponent: ${OmniMindOpponents.chip(widget.engine.p2.def)} '
              '(source ${widget.engine.p2.def.source})',
            ),
            const SizedBox(height: 6),
            const Text(
              '— CPUBRAIN (fight moves) —',
              style: TextStyle(color: Colors.cyan, fontWeight: FontWeight.bold),
            ),
            Text(
              'Difficulty: ${widget.difficulty.toStringAsFixed(2)}',
            ),
            if (decisions.isEmpty)
              const Text('Decisions: none yet')
            else
              for (final d in decisions)
                Text(
                  'f${d.frame} P${d.side + 1} ${d.label} · ${_clock(d.at)}',
                ),
          ],
        ),
      ),
    );
  }
}
