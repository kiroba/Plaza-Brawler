// High scores (spec 4.6): top 10 in sqflite table high_scores(id, initials, score, sign, reached, ts).
// Real: storage on this phone. Ranking rules are in records.dart. Each saved score is also signed as a
// local ARCADE_SCORE event by the caller (omniNode.dispatchEvent), never sent anywhere.
import 'package:sqflite/sqflite.dart';

import 'brawler_db.dart';
import 'package:brawler_core/game/records.dart';

class HighScoreRepo {
  final Future<Database> Function() _open;
  HighScoreRepo({Future<Database> Function()? open})
      : _open = open ?? (() => BrawlerDb.open());

  /// Top 10 of one board ([mode]: 'arcade' or 'endless'), best first.
  /// Never throws (empty on error).
  Future<List<HighScoreEntry>> top({String mode = 'arcade'}) async {
    try {
      final db = await _open();
      final rows = await db.query(
        'high_scores',
        where: 'mode = ?',
        whereArgs: [mode],
        orderBy: 'score DESC, ts ASC',
        limit: HighScoreRules.keep,
      );
      return [for (final r in rows) HighScoreEntry.fromRow(r)];
    } catch (_) {
      return [];
    }
  }

  Future<bool> qualifies(int score, {String mode = 'arcade'}) async =>
      HighScoreRules.qualifies(score, await top(mode: mode));

  /// Saves a score and trims the table to the top 10. Returns the stored entry's rank (1-based) or 0.
  Future<int> add(HighScoreEntry e) async {
    try {
      final db = await _open();
      final clean = HighScoreEntry(
        initials: HighScoreRules.cleanInitials(e.initials),
        score: e.score,
        sign: e.sign,
        reached: e.reached,
        ts: e.ts,
        mode: e.mode,
      );
      final id = await db.insert('high_scores', clean.toRow());
      // Trim only this entry's board; the other board keeps its top 10.
      final all = [
        for (final r in await db.query(
          'high_scores',
          where: 'mode = ?',
          whereArgs: [clean.mode],
        ))
          HighScoreEntry.fromRow(r),
      ];
      final keep = HighScoreRules.rank(all);
      final keepIds = keep.map((x) => x.id).whereType<int>().toList();
      if (keepIds.isNotEmpty) {
        await db.delete(
          'high_scores',
          where:
              'mode = ? AND id NOT IN (${List.filled(keepIds.length, '?').join(',')})',
          whereArgs: [clean.mode, ...keepIds],
        );
      }
      final rank = keep.indexWhere((x) => x.id == id);
      return rank < 0 ? 0 : rank + 1;
    } catch (_) {
      return 0;
    }
  }

  Future<void> clear() async {
    try {
      final db = await _open();
      await db.delete('high_scores');
    } catch (_) {}
  }
}
