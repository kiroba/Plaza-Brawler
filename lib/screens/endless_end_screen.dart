// End of an Endless run. Real: waves cleared, opponents beaten, fighter,
// Run again / Menu. Pops 'again' or 'menu'. Endless has no final win — a
// run ends when the player is down (1P) or both players are down (2P).
import 'package:material_ui/material_ui.dart';

import 'package:brawler_core/game/endless.dart';
import 'brawler_ui.dart';

class EndlessEndScreen extends StatelessWidget {
  final EndlessRun run;

  const EndlessEndScreen({super.key, required this.run});

  @override
  Widget build(BuildContext context) {
    return BrawlerPage(
      title: 'RUN OVER',
      showBack: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 12),
          Text(
            run.wavesCleared > 0 ? 'WAVE ${run.wavesCleared} CLEARED' : 'GOOD FIGHT',
            style: const TextStyle(
              color: BrawlerColors.cyan,
              fontSize: 30,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 16),
          _stat('Waves cleared', '${run.wavesCleared}'),
          _stat('Opponents beaten', '${run.opponentsBeaten}'),
          _stat('Fighter', '${run.player.name} (${run.player.signTitle})'),
          const SizedBox(height: 24),
          BigButton(
            'RUN AGAIN',
            onPressed: () => Navigator.of(context).pop('again'),
          ),
          const SizedBox(height: 12),
          BigButton(
            'MENU',
            color: BrawlerColors.panel,
            textColor: Colors.white,
            onPressed: () => Navigator.of(context).pop('menu'),
          ),
        ],
      ),
    );
  }

  Widget _stat(String k, String v) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        Expanded(
          child: Text(
            k,
            style: const TextStyle(color: Colors.white54, fontSize: 15),
          ),
        ),
        Flexible(
          child: Text(
            v,
            textAlign: TextAlign.right,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      ],
    ),
  );
}
