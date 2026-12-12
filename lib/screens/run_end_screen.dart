// End of an arcade run (spec 4.5). Real: final score, ladder position, continues used, and whether the boss
// fell. Pops true on NEXT; in kiosk mode it goes back to the title after 10 s idle (lib/game/kiosk.dart).
import 'package:material_ui/material_ui.dart';

import 'package:brawler_core/game/arcade.dart';
import 'brawler_ui.dart';

class RunEndScreen extends StatelessWidget {
  final ArcadeRun run;

  /// True only on the run that first unlocked the secret roster (the
  /// arcade flow sets it); a repeat boss win shows no banner.
  final bool secretUnlocked;

  const RunEndScreen({
    super.key,
    required this.run,
    this.secretUnlocked = false,
  });

  @override
  Widget build(BuildContext context) {
    final won = run.status == RunStatus.won;
    return BrawlerPage(
      title: won ? 'YOU BEAT THE 13TH SIGN!' : 'RUN OVER',
      showBack: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 12),
          Text(
            won ? 'CHAMPION' : 'GOOD FIGHT',
            style: TextStyle(
              color: won ? BrawlerColors.gold : BrawlerColors.cyan,
              fontSize: 30,
              fontWeight: FontWeight.w900,
            ),
          ),
          if (won && secretUnlocked) ...[
            const SizedBox(height: 12),
            const Text(
              'SECRET FIGHTER UNLOCKED',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: BrawlerColors.gold,
                fontSize: 18,
                fontWeight: FontWeight.w900,
              ),
            ),
            const Text(
              'The Creepy Man joins character select.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ],
          const SizedBox(height: 16),
          _stat('Score', '${run.score}'),
          _stat('Reached', 'Fight ${run.reached} of ${run.length}'),
          _stat(
            'Continues used',
            '${ArcadeRun.startContinues - run.continuesLeft}',
          ),
          _stat('Fighter', '${run.player.name} (${run.player.signTitle})'),
          const SizedBox(height: 24),
          BigButton('NEXT', onPressed: () => Navigator.of(context).pop(true)),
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
