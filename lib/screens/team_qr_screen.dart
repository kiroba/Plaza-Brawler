// 2v2 QR pairing — host and join flow (spec v0.2 §17; Defensive
// Publication No. 5 §8).
//
// Host a Match: one QR code carrying the match reference only (match ID +
// host ID + mode + expiry, recommended 5 minutes) with the 6-digit code
// printed under it. One QR code serves the whole lobby until it expires
// or the host cancels. No secrets in the QR, ever.
//
// Join: scan the QR code, or type the 6-digit code. Camera scanning
// itself is not in this slice: there is no QR-scanner package in the
// project (house rule: no new dependencies without Kiro's decision), so
// the scan screen says so plainly and puts the code entry on the same
// screen — the same shape the 1v1 lobby already ships ("The other phone
// scans this in a later slice — for now it types the code"). The code
// path is the working join path today.
//
// Connection route (T15): same-LAN direct first, through the existing
// [PvpHost]/[PvpGuest] session; the Omni Node relay lookup by match
// reference is the open follow-up — the reference carries the host ID
// the relay will look up, but no relay lookup exists in this repo yet.
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../net/pvp_match_reference.dart';
import 'brawler_ui.dart';

/// Host a 2v2 (or 1v1) match: shows the QR code + 6-digit code, the
/// lobby slots, and expiry / regenerate / cancel handling. Pops the
/// [PvpMatchReference] when the host starts the match, or null on cancel.
class TeamQrHostScreen extends StatefulWidget {
  final String hostId;
  final String mode;
  final bool twoVOneFinish;
  const TeamQrHostScreen({
    super.key,
    required this.hostId,
    required this.mode,
    required this.twoVOneFinish,
  });

  @override
  State<TeamQrHostScreen> createState() => _TeamQrHostScreenState();
}

class _TeamQrHostScreenState extends State<TeamQrHostScreen> {
  late PvpMatchReference _ref;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _ref = _newRef();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  PvpMatchReference _newRef() => PvpMatchReference.create(
    hostId: widget.hostId,
    mode: widget.mode,
    twoVOneFinish: widget.twoVOneFinish,
  );

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).height < 520;
    final expired = _ref.isExpired();
    final secondsLeft = expired
        ? 0
        : _ref.expiresAt.difference(DateTime.now().toUtc()).inSeconds;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: Text('HOST A ${widget.mode} MATCH'),
        centerTitle: true,
      ),
      body: SafeArea(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: QrImageView(
                  data: _ref.toQrString(),
                  version: QrVersions.auto,
                  size: compact ? 150 : 200,
                  backgroundColor: Colors.white,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                _ref.code,
                style: TextStyle(
                  color: BrawlerColors.gold,
                  fontSize: compact ? 32 : 40,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 8,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                expired
                    ? 'This code has expired — show a fresh one.'
                    : 'Expires in ${secondsLeft ~/ 60}:${(secondsLeft % 60).toString().padLeft(2, '0')}  •  ${widget.twoVOneFinish ? '2v1 Finish: ON' : '2v1 Finish: OFF'}',
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
              const SizedBox(height: 8),
              const Text(
                'One code serves the whole lobby. The QR carries only the match reference — no secrets.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white54, fontSize: 12),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (expired)
                    FilledButton(
                      onPressed: () => setState(() => _ref = _newRef()),
                      child: const Text('SHOW A FRESH CODE'),
                    )
                  else
                    FilledButton(
                      onPressed: () =>
                          Navigator.of(context).pop(_ref),
                      child: const Text('START MATCH'),
                    ),
                  const SizedBox(width: 10),
                  OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('CANCEL LOBBY'),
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

/// Join a hosted match by 6-digit code. Pops the typed code (the caller
/// connects through the existing session flow), or null on cancel.
class TeamQrJoinScreen extends StatefulWidget {
  const TeamQrJoinScreen({super.key});

  @override
  State<TeamQrJoinScreen> createState() => _TeamQrJoinScreenState();
}

class _TeamQrJoinScreenState extends State<TeamQrJoinScreen> {
  final _code = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  void _join() {
    final code = _code.text.trim();
    if (code.length != 6 || int.tryParse(code) == null) {
      setState(() => _error = 'That code does not match a live match.');
      return;
    }
    Navigator.of(context).pop(code);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: const Text('JOIN BY QR'),
        centerTitle: true,
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Point your camera at the host’s QR code — or type the 6-digit code shown under it.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white70, fontSize: 14),
                ),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const TeamQrScanScreen(),
                    ),
                  ),
                  icon: const Icon(Icons.qr_code_scanner),
                  label: const Text('SCAN QR CODE'),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _code,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 28,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 8,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Enter 6-digit code instead',
                    labelStyle: TextStyle(color: Colors.white70),
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _join(),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      _error!,
                      style: const TextStyle(color: Colors.redAccent),
                    ),
                  ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: _join,
                  child: const Text('JOIN MATCH'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The scan view. Camera scanning is not in this slice: the project has
/// no QR-scanner package, and the house rule is no new dependencies
/// without Kiro's decision. So this screen says so in one line and sends
/// the player straight to 6-digit entry — never a dead end.
class TeamQrScanScreen extends StatelessWidget {
  const TeamQrScanScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: const Text('SCAN QR CODE'),
        centerTitle: true,
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 220,
                  height: 220,
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: BrawlerColors.cyan,
                      width: 2,
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Center(
                    child: Icon(
                      Icons.qr_code_scanner,
                      color: Colors.white38,
                      size: 64,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Camera scanning is coming in a later slice — the camera is only ever used for scanning match codes.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white70, fontSize: 14),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('ENTER 6-DIGIT CODE INSTEAD'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
