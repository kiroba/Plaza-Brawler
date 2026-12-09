// 2v2 QR pairing — the match reference (spec v0.2 §17; Defensive
// Publication No. 5 §8). Pure Dart: no Flutter imports, unit-testable in
// the VM (see test/pvp_match_reference_test.dart).
//
// The host's QR code carries a match reference and NOTHING secret:
// Match ID, Host ID, Mode, and Expiry. No password, account token, login,
// payment detail, or any other secret — anyone who photographs the code
// can only try to join that one lobby before it expires. The matching
// 6-digit code is derived from the match id (same scheme as the 1v1
// session code in pvp_session.dart, so a code typed from under a QR code
// joins the same lobby a scan would).
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// Protocol version carried in the QR payload.
const int matchReferenceVersion = 2;

/// How long a match reference lives (spec §17: recommended 5 minutes).
const Duration matchReferenceLifetime = Duration(minutes: 5);

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

List<int> _unhex(String hex) => [
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
];

bool _isHex(String s, int length) =>
    s.length == length &&
    s.codeUnits.every(
      (c) =>
          (c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66),
    );

/// A hosted match's reference: everything a QR code or a 6-digit code
/// needs to carry, and nothing more. Deliberately secret-free.
class PvpMatchReference {
  /// Random 32-hex id of the one hosted match/lobby. Worthless once the
  /// match ends or expires.
  final String matchId;

  /// The host's public player/host identifier, so the joiner or the Omni
  /// Node relay can look up where the match lives.
  final String hostId;

  /// '1v1' or '2v2' Quick Fight, so the joining game opens the right lobby.
  final String mode;

  /// The 2v1 Finish setting state, shown to the joiner before the fight.
  final bool twoVOneFinish;

  /// When this reference stops joining anything (UTC).
  final DateTime expiresAt;

  const PvpMatchReference({
    required this.matchId,
    required this.hostId,
    required this.mode,
    required this.twoVOneFinish,
    required this.expiresAt,
  });

  /// Creates a fresh reference for a hosted match.
  factory PvpMatchReference.create({
    required String hostId,
    required String mode,
    required bool twoVOneFinish,
    DateTime Function()? clock,
  }) {
    final now = (clock ?? DateTime.now)().toUtc();
    final rnd = Random.secure();
    return PvpMatchReference(
      matchId: _hex(List<int>.generate(16, (_) => rnd.nextInt(256))),
      hostId: hostId,
      mode: mode,
      twoVOneFinish: twoVOneFinish,
      expiresAt: now.add(matchReferenceLifetime),
    );
  }

  /// True when the reference has expired (an expired code joins nothing).
  bool isExpired([DateTime? now]) =>
      (now ?? DateTime.now()).toUtc().isAfter(expiresAt);

  /// The exact string encoded in the host's QR code. JSON, four fields,
  /// no secrets: `{v:2, mid, host, mode, t2v1, exp}`.
  String toQrString() => jsonEncode({
    'v': matchReferenceVersion,
    'mid': matchId,
    'host': hostId,
    'mode': mode,
    't2v1': twoVOneFinish,
    'exp': expiresAt.millisecondsSinceEpoch ~/ 1000,
  });

  /// Parses a scanned QR string; returns null when anything is missing,
  /// malformed, or expired (wrong version, bad match id, unknown mode,
  /// bad expiry). Never throws.
  static PvpMatchReference? tryParse(String raw, {DateTime? now}) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final version = decoded['v'];
      final matchId = decoded['mid'];
      final hostId = decoded['host'];
      final mode = decoded['mode'];
      final twoVOneFinish = decoded['t2v1'];
      final exp = decoded['exp'];
      if (version != matchReferenceVersion ||
          matchId is! String ||
          !_isHex(matchId, 32) ||
          hostId is! String ||
          hostId.isEmpty ||
          hostId.length > 128 ||
          (mode != '1v1' && mode != '2v2') ||
          twoVOneFinish is! bool ||
          exp is! int) {
        return null;
      }
      final ref = PvpMatchReference(
        matchId: matchId,
        hostId: hostId,
        mode: mode,
        twoVOneFinish: twoVOneFinish,
        expiresAt: DateTime.fromMillisecondsSinceEpoch(
          exp * 1000,
          isUtc: true,
        ),
      );
      return ref.isExpired(now) ? null : ref;
    } catch (_) {
      return null;
    }
  }

  /// The 6-digit code for this match: first 3 bytes of sha256(matchId)
  /// as a number, mod 1,000,000. Deterministic, so the host can check a
  /// guest-entered code without any lookup.
  String get code {
    final digest = sha256.convert(_unhex(matchId)).bytes;
    final n = (digest[0] << 16) | (digest[1] << 8) | digest[2];
    return (n % 1000000).toString().padLeft(6, '0');
  }

  /// True when [code] is the code for this match.
  bool matchesCode(String code) => code.length == 6 && code == this.code;
}
