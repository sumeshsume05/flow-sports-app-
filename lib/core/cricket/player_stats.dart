import '../../models/match.dart';
import 'match_scoring.dart';
import 'innings_replay.dart';

/// Keys of one player's line inside `Match.playerStats`.
class StatKey {
  static const runs = 'runs';
  static const balls = 'balls';
  static const fours = 'fours';
  static const sixes = 'sixes';
  static const wickets = 'wickets';
  static const bowlBalls = 'bowlBalls';
  static const runsConceded = 'runsConceded';
}

/// Every player's batting and bowling line for one finished match, keyed by
/// player id. Only the two main innings count — super-over runs and wickets
/// are left out on purpose. A player who neither batted nor bowled is absent.
Map<String, Map<String, int>> playerStatsFromState(MatchScoringState state) {
  final out = <String, Map<String, int>>{};
  Map<String, int> line(String id) => out.putIfAbsent(id, () => {});

  for (final innings in state.innings) {
    if (innings.isSuperOver) continue;
    for (final b in innings.result.batters.values) {
      if (b.status == BatterStatus.yetToBat) continue;
      final l = line(b.id);
      l[StatKey.runs] = (l[StatKey.runs] ?? 0) + b.runs;
      l[StatKey.balls] = (l[StatKey.balls] ?? 0) + b.balls;
      l[StatKey.fours] = (l[StatKey.fours] ?? 0) + b.fours;
      l[StatKey.sixes] = (l[StatKey.sixes] ?? 0) + b.sixes;
    }
    for (final w in innings.result.bowlers.values) {
      if (w.legalBalls == 0 && w.runsConceded == 0 && w.wickets == 0) continue;
      final l = line(w.id);
      l[StatKey.wickets] = (l[StatKey.wickets] ?? 0) + w.wickets;
      l[StatKey.bowlBalls] = (l[StatKey.bowlBalls] ?? 0) + w.legalBalls;
      l[StatKey.runsConceded] = (l[StatKey.runsConceded] ?? 0) + w.runsConceded;
    }
  }
  return out;
}

/// One player's totals across every counted match of a season + category.
class PlayerTotals {
  final String id;

  /// The team the player was in the squad of (taken from the match lineups).
  final String teamId;
  int matches = 0;
  int runs = 0;
  int balls = 0;
  int fours = 0;
  int sixes = 0;
  int wickets = 0;
  int bowlBalls = 0;
  int runsConceded = 0;

  PlayerTotals(this.id, this.teamId);

  bool get batted => balls > 0 || runs > 0;
  double get strikeRate => balls == 0 ? 0 : runs * 100 / balls;

  /// Runs conceded per 6 balls (the leaderboard only compares players of the
  /// same tournament, so the over length doesn't need to be carried).
  double get economy => bowlBalls == 0 ? 0 : runsConceded * 6 / bowlBalls;
}

/// A match feeds the leaderboards only if it was played to a result and its
/// stats were saved: walkovers, no-results, unfinished matches, and matches
/// finished before stats were stored are left out.
bool countsForPlayerStats(Match m) =>
    m.hasFinalResult &&
    m.resultType == null &&
    !m.seriesVoid &&
    m.playerStats != null &&
    m.playerStats!.isNotEmpty;

Map<String, PlayerTotals> computePlayerTotals(Iterable<Match> matches) {
  final totals = <String, PlayerTotals>{};
  for (final m in matches) {
    if (!countsForPlayerStats(m)) continue;
    final sideOf = <String, String>{
      for (final id in m.lineupA) id: m.teamA.teamId ?? '',
      for (final id in m.lineupB) id: m.teamB.teamId ?? '',
    };
    for (final e in m.playerStats!.entries) {
      final t = totals.putIfAbsent(e.key, () => PlayerTotals(e.key, sideOf[e.key] ?? ''));
      final l = e.value;
      t.matches++;
      t.runs += l[StatKey.runs] ?? 0;
      t.balls += l[StatKey.balls] ?? 0;
      t.fours += l[StatKey.fours] ?? 0;
      t.sixes += l[StatKey.sixes] ?? 0;
      t.wickets += l[StatKey.wickets] ?? 0;
      t.bowlBalls += l[StatKey.bowlBalls] ?? 0;
      t.runsConceded += l[StatKey.runsConceded] ?? 0;
    }
  }
  return totals;
}

enum LeaderboardKind { runs, wickets, fours, sixes }

/// The ranked list for one board. Ties are broken the way a scorer would:
/// runs → fewer balls faced; wickets → lower economy; fours / sixes → more
/// runs. A final tie falls back to the player id so the order is stable.
List<PlayerTotals> leaderboard(Iterable<PlayerTotals> all, LeaderboardKind kind, {int? limit}) {
  int value(PlayerTotals p) => switch (kind) {
        LeaderboardKind.runs => p.runs,
        LeaderboardKind.wickets => p.wickets,
        LeaderboardKind.fours => p.fours,
        LeaderboardKind.sixes => p.sixes,
      };
  final rows = [
    for (final p in all)
      if (kind == LeaderboardKind.runs ? p.batted : value(p) > 0) p,
  ];
  rows.sort((a, b) {
    final byValue = value(b).compareTo(value(a));
    if (byValue != 0) return byValue;
    final tie = switch (kind) {
      LeaderboardKind.runs => a.balls.compareTo(b.balls),
      LeaderboardKind.wickets => a.economy.compareTo(b.economy),
      _ => b.runs.compareTo(a.runs),
    };
    return tie != 0 ? tie : a.id.compareTo(b.id);
  });
  return limit == null || rows.length <= limit ? rows : rows.sublist(0, limit);
}
