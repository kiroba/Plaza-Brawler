// PLAY TOGETHER hub (Kiro, Dec 11, 2026): every PvP option lives here,
// under one title card — 2v2 linked duels (with its 1v1 / QR-host mode
// select inside) and the LAN PvP lobby (host/join). Solo modes (ARCADE,
// QUICK FIGHT, SURVIVE, ENDLESS) stay on the title screen. The lobby is
// hidden in kiosk mode, as it was when PLAY TOGETHER itself was; 2V2
// stays reachable in kiosk, as its old title card was.
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import 'arcade_flow.dart';
import 'brawler_ui.dart';
import 'pvp_lobby_screen.dart';

class PlayTogetherScreen extends StatelessWidget {
  const PlayTogetherScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return BrawlerPage(
      title: 'PLAY TOGETHER',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          BigButton(
            '2V2 FIGHT',
            icon: Icons.groups,
            color: BrawlerColors.cyan,
            onPressed: () => ArcadeFlow.startQuickFight2v2(),
          ),
          if (!appState.kioskOn)
            BigButton(
              'PVP LOBBY',
              icon: Icons.people,
              onPressed: () => pushNamedPage<void>(
                Routes.pvp,
                const PvpLobbyScreen(),
              ),
            ),
        ],
      ),
    );
  }
}
