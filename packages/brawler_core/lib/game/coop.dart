// Two-player co-op run state (spec v0.5 §6). Pure Dart, mode-agnostic: the
// same wrapper serves Endless 2P and Survive 2P.
//
// Each player fights on their own battlefield — two phones linked, each
// seeing their own fight foreground. The battlefields are independent (wave
// sync between them is open; starting behaviour is independent advance —
// each phone advances its own waves and only shares status). The run ends
// only when BOTH players are down: if one goes down, the other keeps
// fighting alone on their own phone.
class CoopPartnerStatus {
  /// The partner's current wave (Endless) or stage (Survive).
  final int wave;

  /// True once the partner has gone down.
  final bool down;

  const CoopPartnerStatus({required this.wave, required this.down});

  Map<String, dynamic> toJson() => {'wave': wave, 'down': down};

  static CoopPartnerStatus? tryParse(Map<String, dynamic> data) {
    final wave = data['wave'];
    final down = data['down'];
    if (wave is! int || down is! bool) return null;
    return CoopPartnerStatus(wave: wave, down: down);
  }
}

class CoopRun {
  /// True once the local player has gone down.
  bool localDown = false;

  /// The partner's latest status, or null before the first status arrives.
  CoopPartnerStatus? partner;

  /// True once the partner's phone has dropped off the link.
  bool partnerGone = false;

  /// True once the partner has gone down.
  bool get partnerDown => partner?.down ?? false;

  /// The partner's current wave (1 before the first status arrives).
  int get partnerWave => partner?.wave ?? 1;

  /// The run is over only when both players are down.
  bool get bothDown => localDown && partnerDown;

  /// The local player is down but the partner is still fighting: the local
  /// phone waits (the run is not over yet).
  bool get waitingOnPartner => localDown && !partnerDown && !partnerGone;

  /// The partner is down but the local player is still fighting: nothing
  /// changes on this phone except the HUD.
  bool get partnerDownLocalAlive => partnerDown && !localDown;

  void onLocalDown() {
    localDown = true;
  }

  void onPartnerStatus(CoopPartnerStatus status) {
    partner = status;
  }

  void onPartnerGone() {
    partnerGone = true;
  }
}
