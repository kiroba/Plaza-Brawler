import 'package:brawler_core/npc/zodiac_offline.dart';
import 'package:brawler_core/game/specials.dart';
import 'package:test/test.dart';

double _lightness(int argb) {
  final r = ((argb >> 16) & 0xFF) / 255;
  final g = ((argb >> 8) & 0xFF) / 255;
  final b = (argb & 0xFF) / 255;
  final maxC = [r, g, b].reduce((a, b) => a > b ? a : b);
  final minC = [r, g, b].reduce((a, b) => a < b ? a : b);
  return (maxC + minC) / 2;
}

void main() {
  group('projectile colour matches fighter, a little off and brighter', () {
    test('every roster fighter gets a distinct, brighter, opaque tint', () {
      final tints = <int>{};
      for (final f in [...offlineRoster(), bossFighter()]) {
        final tint = Specials.projectileColorOf(f.primary);
        expect(tint >> 24, 0xFF, reason: '${f.name} tint opaque');
        expect(tint, isNot(f.primary), reason: '${f.name} tint is offset');
        expect(
          _lightness(tint),
          greaterThanOrEqualTo(0.52),
          reason: '${f.name} tint stays bright',
        );
        tints.add(tint);
      }
      // Same-primary fighters may share; roster primaries are distinct
      // enough that tints must not collapse to one element colour.
      expect(tints.length, greaterThan(6));
    });

    test('dark and grey primaries still lift to bright energy', () {
      for (final primary in [0xFF101018, 0xFF808080, 0xFF000000]) {
        final tint = Specials.projectileColorOf(primary);
        expect(_lightness(tint), inInclusiveRange(0.52, 0.72));
      }
    });
  });
}
