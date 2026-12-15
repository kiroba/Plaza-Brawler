// 2v2 live sync — the background duel's reduced-rate state channel
// (spec v0.2 §7; Defensive Publication No. 5 §6). Pure Dart, unit-testable
// in the VM (see test/team_sync_test.dart).
//
// Foreground sync runs at the full 1v1 update rate; background sync runs
// at a reduced rate plus interpolation, and the foreground always wins
// when bandwidth is tight. If background state stalls for more than 2
// seconds, the back ring shows a "reconnecting" icon — never blocking the
// foreground fight.
//
// The wire format rides the existing PvP message channel as a
// `duel_state` frame (see [PvpMessage] in pvp_session.dart): one JSON
// object per update with the background duel's frame, both fighters'
// health fractions and positions, and the partner status line. The host
// (or the phone running the background duel) sends; each peer keeps the
// last two snapshots and interpolates between them for the render.

/// Background state stalls longer than this without a snapshot before
/// the back ring shows "reconnecting".
const Duration backgroundStallAfter = Duration(seconds: 2);

/// One background-duel state snapshot: everything the back ring needs to
/// render, and nothing more.
class BackgroundDuelSnapshot {
  /// The background engine's frame when this snapshot was taken.
  final int frame;

  /// Health fractions of the background duel's two fighters (side 0, 1).
  final double hp0;
  final double hp1;

  /// Arena x positions of the background duel's two fighters.
  final double x0;
  final double x1;

  /// The 2v1 ally's health fraction and x, when one has joined the
  /// background duel (null otherwise).
  final double? allyHp;
  final double? allyX;

  /// The partner status line for this snapshot (see
  /// [TeamMatch.partnerStatus]).
  final String status;

  /// True when the background duel has decided.
  final bool over;

  const BackgroundDuelSnapshot({
    required this.frame,
    required this.hp0,
    required this.hp1,
    required this.x0,
    required this.x1,
    this.allyHp,
    this.allyX,
    required this.status,
    required this.over,
  });

  Map<String, dynamic> toJson() => {
    'frame': frame,
    'hp0': hp0,
    'hp1': hp1,
    'x0': x0,
    'x1': x1,
    if (allyHp != null) 'ahp': allyHp,
    if (allyX != null) 'ax': allyX,
    'status': status,
    'over': over,
  };

  /// Decodes a snapshot; returns null when anything is missing or
  /// malformed. Never throws.
  static BackgroundDuelSnapshot? tryParse(Map<String, dynamic> json) {
    try {
      final frame = json['frame'];
      final hp0 = json['hp0'];
      final hp1 = json['hp1'];
      final x0 = json['x0'];
      final x1 = json['x1'];
      final status = json['status'];
      final over = json['over'];
      if (frame is! int ||
          hp0 is! num ||
          hp1 is! num ||
          x0 is! num ||
          x1 is! num ||
          status is! String ||
          over is! bool) {
        return null;
      }
      final allyHp = json['ahp'];
      final allyX = json['ax'];
      if ((allyHp != null && allyHp is! num) ||
          (allyX != null && allyX is! num)) {
        return null;
      }
      return BackgroundDuelSnapshot(
        frame: frame,
        hp0: hp0.toDouble(),
        hp1: hp1.toDouble(),
        x0: x0.toDouble(),
        x1: x1.toDouble(),
        allyHp: (allyHp as num?)?.toDouble(),
        allyX: (allyX as num?)?.toDouble(),
        status: status,
        over: over,
      );
    } catch (_) {
      return null;
    }
  }

  /// Interpolates between this snapshot and [next] at [t] (0..1): x
  /// positions glide; health takes the newer value (health never glides
  /// backwards). Used to render the back ring smoothly at the reduced
  /// background rate.
  BackgroundDuelSnapshot lerpTo(BackgroundDuelSnapshot next, double t) {
    final clamped = t.clamp(0.0, 1.0);
    return BackgroundDuelSnapshot(
      frame: next.frame,
      hp0: next.hp0,
      hp1: next.hp1,
      x0: x0 + (next.x0 - x0) * clamped,
      x1: x1 + (next.x1 - x1) * clamped,
      allyHp: next.allyHp,
      allyX: allyX == null || next.allyX == null
          ? next.allyX
          : allyX! + (next.allyX! - allyX!) * clamped,
      status: next.status,
      over: next.over,
    );
  }
}

/// Receives background-duel snapshots and answers the two questions the
/// back ring asks every frame: what to render, and is the background
/// stalled.
class BackgroundSync {
  BackgroundDuelSnapshot? _prev;
  BackgroundDuelSnapshot? _latest;
  DateTime? _lastReceivedAt;
  final DateTime Function() _clock;

  BackgroundSync({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  /// The snapshot to render right now (interpolated when two are in
  /// hand), or null before the first snapshot arrives.
  BackgroundDuelSnapshot? get current {
    final latest = _latest;
    if (latest == null) return null;
    final prev = _prev;
    if (prev == null || prev.frame == latest.frame) return latest;
    // Interpolate halfway between the last two snapshots: the reduced
    // background rate still reads smoothly.
    return prev.lerpTo(latest, 0.5);
  }

  /// True when no snapshot has arrived for longer than
  /// [backgroundStallAfter] — the back ring shows "reconnecting".
  bool get stalled {
    final last = _lastReceivedAt;
    if (last == null) return false;
    return _clock().difference(last) > backgroundStallAfter;
  }

  /// Records a snapshot that arrived now. Out-of-order snapshots (an
  /// older frame than the latest) are dropped.
  void receive(BackgroundDuelSnapshot snapshot) {
    final latest = _latest;
    if (latest != null && snapshot.frame <= latest.frame) return;
    _prev = latest;
    _latest = snapshot;
    _lastReceivedAt = _clock();
  }
}
