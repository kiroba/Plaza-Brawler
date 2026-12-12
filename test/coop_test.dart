// Pure-Dart tests for 2P co-op run state (spec v0.5 §6). No Flutter imports.
import 'package:plaza_brawler/game/coop.dart';
import 'package:test/test.dart';

void main() {
  group('CoopRun', () {
    test('the run ends only when both players are down', () {
      final coop = CoopRun();
      expect(coop.bothDown, false);
      coop.onLocalDown();
      expect(coop.bothDown, false);
      expect(coop.waitingOnPartner, true);
      coop.onPartnerStatus(const CoopPartnerStatus(wave: 3, down: false));
      expect(coop.bothDown, false);
      expect(coop.partnerWave, 3);
      coop.onPartnerStatus(const CoopPartnerStatus(wave: 3, down: true));
      expect(coop.bothDown, true);
      expect(coop.waitingOnPartner, false);
    });

    test('partner down while local alive changes nothing but the HUD', () {
      final coop = CoopRun();
      coop.onPartnerStatus(const CoopPartnerStatus(wave: 5, down: true));
      expect(coop.partnerDownLocalAlive, true);
      expect(coop.bothDown, false);
      expect(coop.waitingOnPartner, false);
    });

    test('partner gone while local down ends the wait', () {
      final coop = CoopRun();
      coop.onLocalDown();
      expect(coop.waitingOnPartner, true);
      coop.onPartnerGone();
      expect(coop.waitingOnPartner, false);
    });

    test('partner status parses only well-formed payloads', () {
      expect(
        CoopPartnerStatus.tryParse({'wave': 2, 'down': false}),
        isNotNull,
      );
      expect(CoopPartnerStatus.tryParse({'wave': 'two', 'down': false}), isNull);
      expect(CoopPartnerStatus.tryParse({'wave': 2}), isNull);
      expect(CoopPartnerStatus.tryParse({}), isNull);
    });
  });
}
