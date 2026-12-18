import 'package:flow_sports_app/core/cricket/knockout_bracket.dart';
import 'package:flow_sports_app/core/cricket/knockout_series.dart';
import 'package:flow_sports_app/models/match.dart';
import 'package:flow_sports_app/widgets/bracket_tree.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

List<Match> _bracket(int n, {bool bo3 = false}) => generateKnockoutMatchesGeneric(
      seeds: [for (var i = 1; i <= n; i++) BracketSeed(TeamRef(teamId: 't$i', name: 'Team $i'))],
      sport: 'cricket',
      category: 'boys',
      season: '2026',
      bestOfThreeFinal: bo3,
    ).matches;

Future<void> _show(WidgetTester tester, List<Match> matches, Size size) async {
  tester.view.physicalSize = size * 2;
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: BracketTree(knockoutMatches: matches))),
  ));
  await tester.pumpAndSettle();
}

void main() {
  for (final size in const [Size(411, 869), Size(360, 640)]) {
    group('on ${size.width.toInt()}x${size.height.toInt()}', () {
      testWidgets('6 teams: rounds top to bottom, byes named, empty slots say where they come from',
          (tester) async {
        await _show(tester, _bracket(6), size);
        expect(find.text('Quarterfinals'), findsOneWidget);
        expect(find.text('Semifinals'), findsOneWidget);
        expect(find.text('Round of 16'), findsNothing);
        expect(find.text('Bye (skip this round): Team 1, Team 2'), findsOneWidget);
        expect(find.text('Winner of QF1'), findsOneWidget);
        expect(find.text('Winner of QF2'), findsOneWidget);
        expect(find.text('Winner of SF1'), findsOneWidget);
        expect(find.text('Final'), findsOneWidget);
      });

      testWidgets('9 teams add a Round of 16; 8 teams have no byes line', (tester) async {
        await _show(tester, _bracket(9), size);
        expect(find.text('Round of 16'), findsOneWidget);
        expect(find.textContaining('Bye (skip this round)'), findsOneWidget);
        await _show(tester, _bracket(8), size);
        expect(find.text('Round of 16'), findsNothing);
        expect(find.textContaining('Bye'), findsNothing);
      });

      testWidgets('a best-of-3 Final shows the series box', (tester) async {
        await _show(tester, _bracket(5, bo3: true), size);
        expect(find.textContaining('Final — Best of 3'), findsOneWidget);
      });

      testWidgets('a Best of 3 semifinal and Best of 5 final are drawn as series blocks', (tester) async {
        final plain = _bracket(5);
        final ms = expandKnockoutSeries(plain, {'SF1': 3, 'KOF': 5});
        // SF1: first two games won by team 1 (the third is not needed).
        Match done(Match m, MatchResult r) => Match(
              id: m.id,
              sport: m.sport,
              category: m.category,
              season: m.season,
              stage: m.stage,
              matchNumber: m.matchNumber,
              label: m.label,
              matchCode: m.matchCode,
              teamA: m.teamA,
              teamB: m.teamB,
              result: r,
              status: MatchStatus.completed,
              notifyTopic: m.notifyTopic,
              seriesCode: m.seriesCode,
              seriesGame: m.seriesGame,
              seriesBestOf: m.seriesBestOf,
            );
        Match voided(Match m) => Match(
              id: m.id,
              sport: m.sport,
              category: m.category,
              season: m.season,
              stage: m.stage,
              matchNumber: m.matchNumber,
              label: m.label,
              matchCode: m.matchCode,
              teamA: m.teamA,
              teamB: m.teamB,
              status: MatchStatus.upcoming,
              notifyTopic: m.notifyTopic,
              seriesCode: m.seriesCode,
              seriesGame: m.seriesGame,
              seriesBestOf: m.seriesBestOf,
              seriesVoid: true,
            );
        final shown = [
          for (final m in ms)
            if (m.matchCode == 'SF1_G1' || m.matchCode == 'SF1_G2')
              done(m, MatchResult.teamA)
            else if (m.matchCode == 'SF1_G3')
              voided(m)
            else
              m,
        ];
        await _show(tester, shown, size);
        expect(find.text('Semifinal 1 — Best of 3 (2–0)'), findsOneWidget);
        expect(find.text('Semifinal 2'), findsOneWidget);
        expect(find.text('Final — Best of 5 (0–0)'), findsOneWidget);
        // Inside a series block the boxes just say "Game N" (the heading has the name).
        expect(find.text('Game 3'), findsNWidgets(2)); // Semifinal 1 and the Final
        expect(find.text('NOT NEEDED'), findsOneWidget);
        expect(find.text('Game 5'), findsOneWidget);
      });

      testWidgets('a series Final alone (2 teams) and the fixed 4-team shape with series do not crash',
          (tester) async {
        final two = expandKnockoutSeries(
          [
            Match(
              id: 'f',
              sport: 'cricket',
              category: 'boys',
              season: '2026',
              stage: MatchStage.knockout,
              matchNumber: 1,
              label: 'Final',
              matchCode: 'KOF',
              teamA: const TeamRef(teamId: 'a', name: 'A'),
              teamB: const TeamRef(teamId: 'b', name: 'B'),
              status: MatchStatus.upcoming,
              notifyTopic: '',
            ),
          ],
          {'KOF': 3},
        );
        await _show(tester, two, size);
        expect(find.text('Final — Best of 3 (0–0)'), findsOneWidget);
        expect(find.text('Game 3'), findsOneWidget);
      });

      testWidgets('4-team shape with series: stacked full width, readable, slots say where they come from',
          (tester) async {
        Match m(String code, {TeamRef? a, TeamRef? b, MatchSource? sa, MatchSource? sb}) => Match(
              id: code,
              sport: 'cricket',
              category: 'boys',
              season: '2026',
              stage: MatchStage.knockout,
              matchNumber: 1,
              label: switch (code) {
                'KO1' => 'Semifinal 1',
                'KO2' => 'Semifinal 2',
                'KO3' => 'Final Qualifier',
                _ => 'Final',
              },
              matchCode: code,
              teamA: a ?? TeamRef.tbd,
              teamB: b ?? TeamRef.tbd,
              teamASource: sa,
              teamBSource: sb,
              status: MatchStatus.upcoming,
              notifyTopic: '',
            );
        const t = [
          TeamRef(teamId: '1', name: 'Wolves'),
          TeamRef(teamId: '2', name: 'Eagles'),
          TeamRef(teamId: '3', name: 'Hawks'),
          TeamRef(teamId: '4', name: 'Tigers'),
        ];
        final ms = expandKnockoutSeries([
          m('KO1', a: t[0], b: t[1]),
          m('KO2', a: t[2], b: t[3]),
          m('KO3',
              sa: const MatchSource.loserOf('KO1'),
              sb: const MatchSource.winnerOf('KO2')),
          m('KOF',
              sa: const MatchSource.winnerOf('KO1'),
              sb: const MatchSource.winnerOf('KO3')),
        ], {'KO1': 3, 'KO2': 3, 'KOF': 5});
        await _show(tester, ms, size);
        expect(find.text('Semifinal 1 — Best of 3 (0–0)'), findsOneWidget);
        expect(find.text('Semifinal 2 — Best of 3 (0–0)'), findsOneWidget);
        expect(find.text('Game 1'), findsNWidgets(3));
        // Empty Final slots name their source rather than a bare "TBD".
        expect(find.text('Winner of SF1'), findsNWidgets(5));
        expect(find.text('Winner of Qualifier'), findsNWidgets(5));
        // ...and so does the Qualifier itself.
        expect(find.text('Loser of SF1'), findsNWidgets(1));
        expect(find.text('Winner of SF2'), findsNWidgets(1));
        expect(tester.takeException(), isNull);
      });

      testWidgets('cricket 4-team shape: empty slots name their source; badminton keeps TBD', (tester) async {
        List<Match> fixed(String sport) => [
              for (final c in ['KO1', 'KO2', 'KO3', 'KOF'])
                Match(
                  id: c,
                  sport: sport,
                  category: 'boys',
                  season: '2026',
                  stage: MatchStage.knockout,
                  matchNumber: 1,
                  label: c,
                  matchCode: c,
                  teamA: TeamRef.tbd,
                  teamB: TeamRef.tbd,
                  teamASource: switch (c) {
                    'KO3' => const MatchSource.loserOf('KO1'),
                    'KOF' => const MatchSource.winnerOf('KO1'),
                    _ => null,
                  },
                  teamBSource: switch (c) {
                    'KO3' => const MatchSource.winnerOf('KO2'),
                    'KOF' => const MatchSource.winnerOf('KO3'),
                    _ => null,
                  },
                  status: MatchStatus.upcoming,
                  notifyTopic: '',
                ),
            ];
        await _show(tester, fixed('cricket'), size);
        expect(find.text('Loser of SF1'), findsOneWidget);
        expect(find.text('Winner of SF2'), findsOneWidget);
        expect(find.text('Winner of SF1'), findsOneWidget);
        expect(find.text('Winner of Qualifier'), findsOneWidget);

        await _show(tester, fixed('badminton'), size);
        for (final label in ['Loser of SF1', 'Winner of SF2', 'Winner of SF1', 'Winner of Qualifier']) {
          expect(find.text(label), findsNothing, reason: label);
        }
        expect(find.text('TBD'), findsWidgets);
      });

      testWidgets('the fixed 4-team shape is drawn as before (no round headings)', (tester) async {
        final ko = [
          for (final c in ['KO1', 'KO2', 'KO3', 'KOF'])
            Match(
              id: c,
              sport: 'cricket',
              category: 'boys',
              season: '2026',
              stage: MatchStage.knockout,
              matchNumber: 1,
              label: c,
              matchCode: c,
              teamA: TeamRef.tbd,
              teamB: TeamRef.tbd,
              status: MatchStatus.upcoming,
              notifyTopic: '',
            ),
        ];
        await _show(tester, ko, size);
        expect(find.text('Quarterfinals'), findsNothing);
        expect(find.text('Semifinals'), findsNothing);
        expect(find.text('TBD'), findsWidgets);
      });
    });
  }
}
