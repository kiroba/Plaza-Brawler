// TEMP DEBUG telemetry (Dec 6, 2026): what OmniMind and CpuBrain actually did
// in this fight, so the split between them is visible on screen. Read-only:
// the recorders below only observe calls the game already makes — no new
// call sites, no extra daemon polling, no effect on fight behavior, RNG, or
// determinism. Pure Dart (no Flutter), like the rest of lib/game/.
// Delete with lib/screens/telemetry_overlay.dart + the wiring in
// fighter_screen.dart to remove the whole overlay.
import 'input.dart';

/// One OmniMind generate-asset call the game already made: sign + seed asked
/// for, how long it took, and what came back. Never carries a token.
class OmniMindCall {
  final String sign;
  final int seed;
  final int latencyMs;
  final String outcome;
  final DateTime at;

  const OmniMindCall({
    required this.sign,
    required this.seed,
    required this.latencyMs,
    required this.outcome,
    required this.at,
  });
}

/// One CPU move decision: the engine frame it was made on, which side's
/// brain made it, and the move it chose.
class CpuDecision {
  final int frame;
  final int side;
  final String label;
  final DateTime at;

  const CpuDecision({
    required this.frame,
    required this.side,
    required this.label,
    required this.at,
  });
}

/// The rolling record for the current fight. One global instance; the fight
/// screen resets it when a new engine is built.
class FightTelemetry {
  static const int maxCpuDecisions = 8;

  OmniMindCall? lastOmniMindCall;

  final List<CpuDecision> _cpu = [];

  /// Newest last; at most [maxCpuDecisions].
  List<CpuDecision> get cpuDecisions => List.unmodifiable(_cpu);

  String? _lastCpuLabel;
  int _lastCpuFrame = -1000000;

  void recordOmniMind({
    required String sign,
    required int seed,
    required int latencyMs,
    required String outcome,
  }) {
    lastOmniMindCall = OmniMindCall(
      sign: sign,
      seed: seed,
      latencyMs: latencyMs,
      outcome: outcome,
      at: DateTime.now(),
    );
  }

  /// Record a CPU decision. Consecutive repeats of the same label collapse
  /// into one entry (a 40-frame approach is one decision, not 40), unless
  /// more than 10 frames passed since the last one — so a repeated press
  /// after a pause still shows up.
  void recordCpu(int frame, int side, String label) {
    if (label.isEmpty) return;
    if (label == _lastCpuLabel && frame - _lastCpuFrame <= 10) return;
    _lastCpuLabel = label;
    _lastCpuFrame = frame;
    _cpu.add(
      CpuDecision(frame: frame, side: side, label: label, at: DateTime.now()),
    );
    while (_cpu.length > maxCpuDecisions) {
      _cpu.removeAt(0);
    }
  }

  void reset() {
    lastOmniMindCall = null;
    _cpu.clear();
    _lastCpuLabel = null;
    _lastCpuFrame = -1000000;
  }
}

final fightTelemetry = FightTelemetry();

/// One-word label for what a CPU intent does, '' when it does nothing.
/// Presses win over movement: the button pressed is the decision.
String cpuDecisionLabel(FighterIntent intent) {
  final b = intent.bits;
  if (b == 0) return '';
  if (b & FighterIntent.special != 0) return 'SPECIAL';
  if (b & FighterIntent.hp != 0) return 'HP';
  if (b & FighterIntent.hk != 0) return 'HK';
  if (b & FighterIntent.lp != 0) return 'LP';
  if (b & FighterIntent.lk != 0) return 'LK';
  if (b & FighterIntent.throwBtn != 0) return 'THROW';
  if (b & FighterIntent.block != 0) return 'BLOCK';
  if (b & FighterIntent.up != 0) return 'JUMP';
  if (b & FighterIntent.crouch != 0) return 'CROUCH';
  if (b & FighterIntent.left != 0) return 'MOVE LEFT';
  if (b & FighterIntent.right != 0) return 'MOVE RIGHT';
  return '';
}
