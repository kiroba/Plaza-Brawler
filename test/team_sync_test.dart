// 2v2 background sync tests (spec v0.2 §7; Defensive Publication No. 5
// §6). Pure Dart.
import 'package:plaza_brawler/net/team_sync.dart';
import 'package:test/test.dart';

BackgroundDuelSnapshot _snap({
  int frame = 0,
  double hp0 = 1.0,
  double hp1 = 1.0,
  double x0 = 200,
  double x1 = 440,
  String status = 'Partner even',
  bool over = false,
}) => BackgroundDuelSnapshot(
  frame: frame,
  hp0: hp0,
  hp1: hp1,
  x0: x0,
  x1: x1,
  status: status,
  over: over,
);

void main() {
  group('BackgroundDuelSnapshot', () {
    test('JSON round-trip, with and without a 2v1 ally', () {
      final s = _snap(frame: 120, hp0: 0.6, x0: 210);
      final back = BackgroundDuelSnapshot.tryParse(s.toJson());
      expect(back, isNotNull);
      expect(back!.frame, 120);
      expect(back.hp0, 0.6);
      expect(back.x0, 210);
      expect(back.allyHp, isNull);

      final withAlly = const BackgroundDuelSnapshot(
        frame: 130,
        hp0: 0.5,
        hp1: 0.4,
        x0: 220,
        x1: 400,
        allyHp: 0.3,
        allyX: 180,
        status: 'Partner winning',
        over: false,
      );
      final back2 = BackgroundDuelSnapshot.tryParse(withAlly.toJson());
      expect(back2!.allyHp, 0.3);
      expect(back2.allyX, 180);
    });

    test('malformed snapshots are rejected, never thrown', () {
      expect(BackgroundDuelSnapshot.tryParse({}), isNull);
      expect(
        BackgroundDuelSnapshot.tryParse({'frame': 'x', 'hp0': 1}),
        isNull,
      );
    });

    test('lerp glides positions but takes the newer health', () {
      final a = _snap(frame: 0, hp0: 1.0, x0: 200);
      final b = _snap(frame: 30, hp0: 0.5, x0: 260);
      final mid = a.lerpTo(b, 0.5);
      expect(mid.x0, 230);
      expect(mid.hp0, 0.5);
      expect(mid.frame, 30);
    });
  });

  group('BackgroundSync', () {
    test('current is null before the first snapshot, then the latest', () {
      final sync = BackgroundSync();
      expect(sync.current, isNull);
      expect(sync.stalled, isFalse);
      sync.receive(_snap(frame: 10, x0: 200));
      expect(sync.current!.frame, 10);
      sync.receive(_snap(frame: 20, x0: 220));
      expect(sync.current!.frame, 20);
      expect(sync.current!.x0, 210); // interpolated halfway
    });

    test('out-of-order snapshots are dropped', () {
      final sync = BackgroundSync();
      sync.receive(_snap(frame: 20));
      sync.receive(_snap(frame: 10));
      expect(sync.current!.frame, 20);
    });

    test('stalls after 2 seconds without a snapshot', () {
      var now = DateTime(2026, 12, 4, 21, 0, 0);
      final sync = BackgroundSync(clock: () => now);
      sync.receive(_snap(frame: 10));
      expect(sync.stalled, isFalse);
      now = now.add(const Duration(seconds: 2));
      expect(sync.stalled, isFalse);
      now = now.add(const Duration(milliseconds: 1));
      expect(sync.stalled, isTrue);
      sync.receive(_snap(frame: 11));
      expect(sync.stalled, isFalse);
    });
  });
}
