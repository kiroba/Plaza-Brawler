// Two-player co-op link (Dec 5, 2026): the status-only channel between the
// two phones in an Endless or Survive 2P run. Each phone fights its own
// battlefield, so no inputs ever cross this link — only run status: the
// current wave/stage and whether that side has gone down. The run ends
// only when both sides are down (see lib/game/coop.dart).
import 'dart:async';

import '../game/coop.dart';
import 'pvp_session.dart';

/// The other phone's run status, as last heard.
class CoopLink {
  final PvpSession _session;
  final StreamController<CoopPartnerStatus> _partner =
      StreamController<CoopPartnerStatus>.broadcast();
  final StreamController<void> _gone = StreamController<void>.broadcast();
  late final StreamSubscription<PvpMessage> _sub;

  CoopLink(this._session) {
    _sub = _session.messages.listen((message) {
      if (message.type != PvpMessage.coop) return;
      final status = CoopPartnerStatus.tryParse(message.data);
      if (status != null) _partner.add(status);
    });
    _session.done.then((_) {
      if (!_gone.isClosed) _gone.add(null);
    });
  }

  /// The partner's status as it arrives.
  Stream<CoopPartnerStatus> get partner => _partner.stream;

  /// Fires once when the partner's phone drops off the link.
  Stream<void> get gone => _gone.stream;

  /// Sends this side's current status to the partner.
  void sendStatus({required int wave, required bool down}) {
    _session.send(
      PvpMessage(PvpMessage.coop, _session.sessionId, {
        'wave': wave,
        'down': down,
      }),
    );
  }

  Future<void> dispose() async {
    await _sub.cancel();
    await _partner.close();
    await _gone.close();
  }
}
