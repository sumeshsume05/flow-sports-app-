import 'package:flow_sports_app/core/utils/match_export.dart';
import 'package:flow_sports_app/models/match.dart';
import 'package:flutter_test/flutter_test.dart';

// CSV export of a cricket series: every game is its own row with its own
// code, and a game nobody needs says so instead of "upcoming".

Match _game(int n, {bool voided = false, MatchResult? result}) => Match(
      id: 'g$n',
      sport: 'cricket',
      category: 'boys',
      season: '2026',
      stage: MatchStage.knockout,
      matchNumber: n,
      label: 'Semifinal 1 — Game $n',
      matchCode: 'SF1_G$n',
      teamA: const TeamRef(teamId: 'a', name: 'Reds'),
      teamB: const TeamRef(teamId: 'b', name: 'Blues'),
      result: result,
      status: result == null ? MatchStatus.upcoming : MatchStatus.completed,
      notifyTopic: '',
      seriesCode: 'SF1',
      seriesGame: n,
      seriesBestOf: 3,
      seriesVoid: voided,
    );

void main() {
  test('one row per game, with the game code, and not-needed games say so', () {
    final csv = buildMatchesCsv([
      _game(3, voided: true),
      _game(1, result: MatchResult.teamA),
      _game(2, result: MatchResult.teamA),
    ]);
    final rows = csv.split(RegExp(r'\r?\n'));
    expect(rows.length, 4); // header + 3 games
    expect(rows[1], contains('SF1_G1'));
    expect(rows[1], contains('completed'));
    expect(rows[3], contains('SF1_G3'));
    expect(rows[3], contains('not needed'));
    expect(rows[3], isNot(contains('upcoming')));
  });

  test('a normal upcoming match still says upcoming', () {
    final csv = buildMatchesCsv([_game(3)]);
    expect(csv, contains('upcoming'));
    expect(csv, isNot(contains('not needed')));
  });
}
