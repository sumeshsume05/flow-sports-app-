import '../../models/match.dart';

/// Knockout series for cricket: any knockout round can be a single match, a
/// Best of 3 or a Best of 5. Pure logic — no Firestore here.
///
/// How a series is stored: every game is its own match, all sharing the
/// round's [Match.seriesCode] and the same teams/sources. Later rounds name
/// the *series* (e.g. `winnerOf('SF1')`) as their source, so the winner only
/// moves on once the series is decided. Games nobody needs any more are
/// flagged [Match.seriesVoid] — they stay `upcoming`, nothing is deleted.

/// Series lengths the admin can pick: 1 = a single match.
const seriesLengths = [1, 3, 5];

/// Wins that decide a series of [bestOf] games (Best of 3 → 2, Best of 5 → 3).
int winsNeeded(int bestOf) => bestOf ~/ 2 + 1;

/// The fewest games a series of [bestOf] can last.
int minGames(int bestOf) => bestOf <= 1 ? 1 : winsNeeded(bestOf);

String seriesLabel(int bestOf) => bestOf <= 1 ? 'Single match' : 'Best of $bestOf';

/// Where a series stands. [games] are every game of one series, in any order.
class SeriesStatus {
  final int bestOf;
  final int winsA;
  final int winsB;
  final int played;
  final int total;
  final TeamRef teamA;
  final TeamRef teamB;

  const SeriesStatus({
    required this.bestOf,
    required this.winsA,
    required this.winsB,
    required this.played,
    required this.total,
    required this.teamA,
    required this.teamB,
  });

  int get needed => winsNeeded(bestOf);
  bool get decided => winsA >= needed || winsB >= needed;

  /// 'A' or 'B' once decided.
  String? get winnerSide => winsA >= needed ? 'A' : (winsB >= needed ? 'B' : null);
  TeamRef? get winner => switch (winnerSide) { 'A' => teamA, 'B' => teamB, _ => null };
  TeamRef? get loser => switch (winnerSide) { 'A' => teamB, 'B' => teamA, _ => null };

  /// "1–0" from team A's side.
  String get scoreText => '$winsA–$winsB';
}

bool _counts(Match g) =>
    g.hasFinalResult && (g.result == MatchResult.teamA || g.result == MatchResult.teamB);

SeriesStatus seriesStatus(List<Match> games) {
  assert(games.isNotEmpty);
  final ordered = [...games]..sort((a, b) => (a.seriesGame ?? 0).compareTo(b.seriesGame ?? 0));
  var a = 0;
  var b = 0;
  var played = 0;
  for (final g in ordered) {
    if (!_counts(g)) continue;
    played++;
    if (g.result == MatchResult.teamA) a++;
    if (g.result == MatchResult.teamB) b++;
  }
  return SeriesStatus(
    bestOf: ordered.first.seriesBestOf ?? ordered.length,
    winsA: a,
    winsB: b,
    played: played,
    total: ordered.length,
    // Every game of a series is generated with identical teams, so any one
    // names the two sides consistently.
    teamA: ordered.first.teamA,
    teamB: ordered.first.teamB,
  );
}

/// The games of series [code] among [all], in game order.
List<Match> gamesOfSeries(String code, List<Match> all) => [
      for (final m in all)
        if (m.seriesCode == code) m,
    ]..sort((a, b) => (a.seriesGame ?? 0).compareTo(b.seriesGame ?? 0));

/// True for a game that cannot be started because the series is already won.
bool isGameVoid(Match m) => m.seriesVoid && m.result == null && m.status == MatchStatus.upcoming;

/// Which games' "not needed" flag must change, given the series' games as
/// they will be saved. A game is not needed when the series is decided and it
/// has no result, no balls and was not chosen to be played anyway; a game that
/// is needed again (a result was corrected) is switched back on.
/// Only games whose flag actually changes are returned (id → new value).
Map<String, bool> seriesVoidChanges(List<Match> games) {
  final decided = seriesStatus(games).decided;
  final out = <String, bool>{};
  for (final g in games) {
    final want = decided &&
        g.result == null &&
        g.status == MatchStatus.upcoming &&
        g.innings.isEmpty &&
        !g.seriesKeep;
    if (want != g.seriesVoid) out[g.id] = want;
  }
  return out;
}

/// Who won and who lost the knockout round [code], whether it is one match or
/// a series. [exists] is false when the bracket has no such round.
class KnockoutOutcome {
  final bool exists;
  final TeamRef? winner;
  final TeamRef? loser;

  const KnockoutOutcome({required this.exists, this.winner, this.loser});

  bool get decided => winner != null;
}

KnockoutOutcome knockoutOutcome(String code, List<Match> all) {
  final games = gamesOfSeries(code, all);
  if (games.isNotEmpty) {
    final s = seriesStatus(games);
    return KnockoutOutcome(exists: true, winner: s.winner, loser: s.loser);
  }
  for (final m in all) {
    if (m.matchCode != code || m.inSeries) continue;
    final ok = m.hasFinalResult && (m.result == MatchResult.teamA || m.result == MatchResult.teamB);
    if (!ok) return const KnockoutOutcome(exists: true);
    final aWon = m.result == MatchResult.teamA;
    return KnockoutOutcome(
      exists: true,
      winner: aWon ? m.teamA : m.teamB,
      loser: aWon ? m.teamB : m.teamA,
    );
  }
  return const KnockoutOutcome(exists: false);
}

/// The code of one game of series [seriesCode].
String seriesGameCode(String seriesCode, int game) => '${seriesCode}_G$game';

/// The series code a game's match code belongs to ('SF1_G2' → 'SF1'); any
/// other code is returned unchanged.
String baseMatchCode(String matchCode) => matchCode.replaceFirst(RegExp(r'_G\d+$'), '');

/// Turns a generated single-match bracket into one where chosen rounds are
/// series. [bestOfByCode] maps a round's match code to 1, 3 or 5 (missing or 1
/// = unchanged). Every game of a series carries the round's teams and sources,
/// so one pass of the usual slot resolver fills all of them together. Match
/// numbers are renumbered in order from the first match's number.
List<Match> expandKnockoutSeries(List<Match> bracket, Map<String, int> bestOfByCode) {
  final out = <Match>[];
  var number = bracket.isEmpty ? 1 : bracket.first.matchNumber;
  for (final m in bracket) {
    final n = bestOfByCode[m.matchCode] ?? 1;
    if (n <= 1) {
      out.add(_copy(m, number: number++));
      continue;
    }
    for (var i = 1; i <= n; i++) {
      out.add(_copy(
        m,
        number: number++,
        code: seriesGameCode(m.matchCode, i),
        label: '${m.label} — Game $i',
        seriesCode: m.matchCode,
        seriesGame: i,
        seriesBestOf: n,
      ));
    }
  }
  return out;
}

Match _copy(
  Match m, {
  required int number,
  String? code,
  String? label,
  String? seriesCode,
  int? seriesGame,
  int? seriesBestOf,
}) =>
    Match(
      id: m.id,
      sport: m.sport,
      category: m.category,
      season: m.season,
      stage: m.stage,
      matchNumber: number,
      label: label ?? m.label,
      matchCode: code ?? m.matchCode,
      section: m.section,
      teamA: m.teamA,
      teamB: m.teamB,
      teamASource: m.teamASource,
      teamBSource: m.teamBSource,
      status: m.status,
      notifyTopic: m.notifyTopic,
      seriesCode: seriesCode,
      seriesGame: seriesGame,
      seriesBestOf: seriesBestOf,
    );
