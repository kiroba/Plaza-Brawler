# AGENTS.md — Plaza-Brawler

Rules for any AI agent working in this repository. Owner: Kiro. Keeper of the
project source of truth: George. If this file conflicts with the source of
truth ("Omniverse Status for NotebookLM — FINAL Source of Truth (Nov 6, 2026)",
Google Doc), the source of truth wins — flag the conflict to George.

## Project
Flutter/Dart 3 fighting game. Public playtest: Nov 28, 2026 (STLGameDev).
Feature freeze: Sun Nov 22, 2026. After the freeze, fixes only.

## Hard rules
- `packages/brawler_core/lib/game/` is pure Dart: NO Flutter imports, NO `dart:ui` imports. Ever.
- No JavaScript anywhere in this project.
- `omni_core_ui` is pinned to git ref v0.1.3 in pubspec.yaml. Do not bump it
  without Kiro's decision recorded in the source of truth first.
- minSdk is 26. Do not raise it.
- No new dependencies without Kiro's decision recorded in the source of truth.
- No work on The-Omni-Hub (frozen until after the playtest).

## Before opening any PR
- `flutter analyze` — zero errors, zero warnings.
- `flutter test` — all tests pass. Run both locally and say so in the PR.
- One small PR per issue; reference the issue number; keep changes
  single-purpose.

## Releases
- Never hand-build or hand-upload release APKs; releases come from CI.
- Any APK with package name `com.omniverse.node` (Omni Node) is built ONLY by
  the kiroba/Omni-Node-Daemon CI tag pipeline — never locally.

## Shipped features — do not regress
Kiosk mode (PIN + attract), the arcade ladder (11 Zodiac signs + Ophiuchus
boss), Omni Node match sharing, and feedback CSV export via share_plus.
Tests exist for these; keep them green.

## Endless mode (spec v0.5, Dec 5, 2026; branch `feature/endless-mode`, unmerged)
- Waves of 1/2/3 opponents (`EndlessRun`, `packages/brawler_core/lib/game/endless.dart`), boss
  waves every 10th (Ophiuchus, up to 3 minions at 75/50/25% boss HP),
  scaling +5% HP/damage a wave after wave 3 (tuning knob), items (small/big
  heart, fist, shield; 30 s and every 5th kill; kind and buff durations
  random) via `MatchEngine` mode `'endless'` + `extras`. Endless = no round
  timer, one round, wave ends on all-enemies-KO; a player KO ends the run
  (1P) or waits on the partner (2P, `CoopRun` in `packages/brawler_core/lib/game/coop.dart` —
  sync is `p2p_net` `{"type":"endless_status","wave","down"}`, starting
  behavior: wave cadence is local). **2P Endless reuses the 2v2 linked-duels
  model** (each player their own battlefield, `mode: 'endless'`,
  `coopMode: true` on the fight screen) but runs on its own branch: the
  two branches share `CoopRun` + the sync transport and must NOT be merged
  together. **Do not extend:** bosses after Ophiuchus, wave sync, health
  refill, best-wave persistence, wave rewards, title-screen placement.
- **Projectile special combo (Dec 5, 2026, game-wide, no new buttons):**
  sequence direction, then LP, HP, LK in order, ≤1 s between presses, costs
  25% meter, moderate damage (14 + power-scaled), direction fixed per
  fighter in `ComboSpecial.directions` (`packages/brawler_core/lib/game/combo_special.dart`) —
  Aries forward, Taurus down, Gemini forward, Cancer back, Leo forward,
  Virgo down, Libra back, Scorpio forward, Sagittarius down, Capricorn back,
  Aquarius forward, Pisces down, Ophiuchus forward. Fired as a projectile
  (`'combo_blast'`) with `FIGHTER_COMBO_BLAST` event; tracked in
  `MatchEngine._trackCombo` (runs for every fighter, including extras and
  the player in every mode). Combo input does NOT touch the fixed button
  layout.
