// 2v2 QR match reference tests (spec v0.2 §17; Defensive Publication
// No. 5 §8). Pure Dart.
import 'package:plaza_brawler/net/pvp_match_reference.dart';
import 'package:test/test.dart';

void main() {
  group('PvpMatchReference', () {
    test('create + QR round-trip carries only the reference, no secrets', () {
      final ref = PvpMatchReference.create(
        hostId: 'host-abc',
        mode: '2v2',
        twoVOneFinish: true,
      );
      final qr = ref.toQrString();
      expect(qr.contains('token'), isFalse);
      expect(qr.contains('secret'), isFalse);
      expect(qr.contains('password'), isFalse);
      expect(qr.contains('key'), isFalse);
      final parsed = PvpMatchReference.tryParse(qr);
      expect(parsed, isNotNull);
      expect(parsed!.matchId, ref.matchId);
      expect(parsed.hostId, 'host-abc');
      expect(parsed.mode, '2v2');
      expect(parsed.twoVOneFinish, isTrue);
      expect(parsed.isExpired(), isFalse);
    });

    test('the 6-digit code is deterministic and matches', () {
      final ref = PvpMatchReference.create(
        hostId: 'host-abc',
        mode: '1v1',
        twoVOneFinish: false,
      );
      expect(ref.code.length, 6);
      expect(int.tryParse(ref.code), isNotNull);
      expect(ref.matchesCode(ref.code), isTrue);
      expect(ref.matchesCode('000000'), isFalse);
    });

    test('expired references parse to null', () {
      final ref = PvpMatchReference.create(
        hostId: 'host-abc',
        mode: '2v2',
        twoVOneFinish: false,
      );
      final later = ref.expiresAt.add(const Duration(seconds: 1));
      expect(PvpMatchReference.tryParse(ref.toQrString(), now: later), isNull);
      expect(ref.isExpired(later), isTrue);
    });

    test('malformed QR strings are rejected, never thrown', () {
      expect(PvpMatchReference.tryParse(''), isNull);
      expect(PvpMatchReference.tryParse('not json'), isNull);
      expect(PvpMatchReference.tryParse('{"v":1}'), isNull);
      expect(
        PvpMatchReference.tryParse(
          '{"v":2,"mid":"xyz","host":"h","mode":"2v2","t2v1":false,"exp":9999999999}',
        ),
        isNull,
      );
      expect(
        PvpMatchReference.tryParse(
          '{"v":2,"mid":"${'a' * 32}","host":"h","mode":"3v3","t2v1":false,"exp":9999999999}',
        ),
        isNull,
      );
    });

    test('references live about five minutes', () {
      final ref = PvpMatchReference.create(
        hostId: 'host-abc',
        mode: '2v2',
        twoVOneFinish: false,
      );
      final life = ref.expiresAt.difference(DateTime.now().toUtc());
      expect(life.inMinutes, greaterThanOrEqualTo(4));
      expect(life.inMinutes, lessThanOrEqualTo(5));
    });
  });
}
