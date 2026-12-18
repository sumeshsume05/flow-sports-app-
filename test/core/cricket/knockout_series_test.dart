import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flow_sports_app/core/cricket/knockout_bracket.dart';
import 'package:flow_sports_app/core/cricket/knockout_series.dart';
import 'package:flow_sports_app/core/cricket/tournament_plan.dart';
import 'package:flow_sports_app/core/utils/bracket_resolver.dart';
import 'package:flow_sports_app/core/utils/podium_resolver.dart';
import 'package:flow_sports_app/models/match.dart';
import 'package:flow_sports_app/models/standing_row.dart';
import 'package:flow_sports_app/services/cricket_knockout.dart';
import 'package:flow_sports_app/services/firestore_service.dart';
import 'package:flutter_test/flutter_test.dart';

// Best of 3 / Best of 5 knockout rounds for cricket: generation, who advances,
// the "not needed" games, corrections, and the podium.

Match game(
  String id,
  String series,
  int n,
  int of, {
  MatchResult? result,
  MatchStatus? status,
  bool seriesVoid = false,
  bool keep = false,
}) =>
    Match(
      id: id,
      sport: 'cricket',
      category: 'boys',
      season: '2026',
      stage: MatchStage.knockout,
      matchNumber: n,
      label: '$series — Game $n',
      matchCode: '${series}_G$n',
      teamA: const TeamRef(teamId: 'a', name: 'A'),
      teamB: const TeamRef(teamId: 'b', name: 'B'),
      result: result,
      status: status ?? (result == null ? MatchStatus.upcoming : MatchStatus.completed),
      notifyTopic: 'cricket_boys',
      seriesCode: series,
      seriesGame: n,
      seriesBestOf: of,
      seriesVoid: seriesVoid,
      seriesKeep: keep,
    );

const a = MatchResult.teamA;
const b = MatchResult.teamB;

void main() {
  group('series maths', () {
    test('wins needed and shortest series', () {
      expect(winsNeeded(3), 2);
      expect(winsNeeded(5), 3);
      expect(minGames(1), 1);
      expect(minGames(3), 2);
      expect(minGames(5), 3);
    });

    test('status: undecided, decided, and either side', () {
      final undecided = seriesStatus([
        game('1', 'SF1', 1, 3, result: a),
        game('2', 'SF1', 2, 3, result: b),
        game('3', 'SF1', 3, 3),
      ]);
      expect(undecided.decided, isFalse);
      expect(undecided.scoreText, '1–1');
      expect(undecided.winner, isNull);

      final aWins = seriesStatus([
        game('1', 'SF1', 1, 3, result: a),
        game('2', 'SF1', 2, 3, result: a),
        game('3', 'SF1', 3, 3),
      ]);
      expect(aWins.decided, isTrue);
      expect(aWins.winner?.teamId, 'a');
      expect(aWins.loser?.teamId, 'b');

      final bWins = seriesStatus([
        game('1', 'SF1', 1, 5, result: b),
        game('2', 'SF1', 2, 5, result: a),
        game('3', 'SF1', 3, 5, result: b),
        game('4', 'SF1', 4, 5, result: b),
        game('5', 'SF1', 5, 5),
      ]);
      expect(bWins.winnerSide, 'B');
      expect(bWins.scoreText, '1–3');
    });

    test('a game that is live or has no result is not counted', () {
      final s = seriesStatus([
        game('1', 'SF1', 1, 3, result: a),
        game('2', 'SF1', 2, 3, status: MatchStatus.live),
        game('3', 'SF1', 3, 3),
      ]);
      expect(s.winsA, 1);
      expect(s.played, 1);
    });
  });

  group('not needed games', () {
    test('a won series marks its unplayed games, and only those', () {
      final games = [
        game('1', 'SF1', 1, 3, result: a),
        game('2', 'SF1', 2, 3, result: a),
        game('3', 'SF1', 3, 3),
      ];
      expect(seriesVoidChanges(games), {'3': true});
    });

    test('nothing changes while the series is still open', () {
      expect(seriesVoidChanges([
        game('1', 'SF1', 1, 3, result: a),
        game('2', 'SF1', 2, 3),
        game('3', 'SF1', 3, 3),
      ]), isEmpty);
    });

    test('a corrected result brings the game back', () {
      final games = [
        game('1', 'SF1', 1, 3, result: a),
        game('2', 'SF1', 2, 3, result: b),
        game('3', 'SF1', 3, 3, seriesVoid: true),
      ];
      expect(seriesVoidChanges(games), {'3': false});
    });

    test('a game the admin chose to play anyway is never marked again', () {
      final games = [
        game('1', 'SF1', 1, 3, result: a),
        game('2', 'SF1', 2, 3, result: a),
        game('3', 'SF1', 3, 3, keep: true),
      ];
      expect(seriesVoidChanges(games), isEmpty);
    });

    test('a game with balls scored is never marked not needed', () {
      final games = [
        game('1', 'SF1', 1, 3, result: a),
        game('2', 'SF1', 2, 3, result: a),
        game('3', 'SF1', 3, 3, status: MatchStatus.live),
      ];
      expect(seriesVoidChanges(games), isEmpty);
    });

    test('Best of 5 won 3-0 marks both spare games', () {
      final games = [
        for (var i = 1; i <= 3; i++) game('$i', 'KOF', i, 5, result: a),
        game('4', 'KOF', 4, 5),
        game('5', 'KOF', 5, 5),
      ];
      expect(seriesVoidChanges(games), {'4': true, '5': true});
    });

    test('isGameVoid is only true for an untouched, flagged game', () {
      expect(isGameVoid(game('3', 'SF1', 3, 3, seriesVoid: true)), isTrue);
      expect(isGameVoid(game('3', 'SF1', 3, 3)), isFalse);
      expect(isGameVoid(game('3', 'SF1', 3, 3, seriesVoid: true, result: a)), isFalse);
    });
  });

  group('expanding a bracket into series', () {
    List<Match> bracket() => generateKnockoutMatches(
          top4Seeds: [
            for (var i = 1; i <= 4; i++) StandingRow(teamId: 't$i', teamName: 'T$i'),
          ],
          sport: 'cricket',
          category: 'boys',
          season: '2026',
        );

    test('single everywhere is unchanged apart from numbering', () {
      final out = expandKnockoutSeries(bracket(), const {});
      expect(out.map((m) => m.matchCode), ['KO1', 'KO2', 'KO3', 'KOF']);
      expect(out.every((m) => !m.inSeries), isTrue);
    });

    test('a Best of 3 semifinal and Best of 5 final make every game up front', () {
      final out = expandKnockoutSeries(bracket(), {'KO1': 3, 'KOF': 5});
      expect(out.map((m) => m.matchCode), [
        'KO1_G1', 'KO1_G2', 'KO1_G3', 'KO2', 'KO3',
        'KOF_G1', 'KOF_G2', 'KOF_G3', 'KOF_G4', 'KOF_G5',
      ]);
      expect(out.map((m) => m.matchNumber), [for (var i = 1; i <= 10; i++) i]);
      final sf = out.where((m) => m.seriesCode == 'KO1').toList();
      expect(sf.map((m) => m.seriesGame), [1, 2, 3]);
      expect(sf.every((m) => m.seriesBestOf == 3), isTrue);
      expect(sf.first.label, 'Semifinal 1 — Game 1');
      expect(out.last.label, 'Final — Game 5');
    });

    test('every game of a series carries the same teams and sources', () {
      final out = expandKnockoutSeries(bracket(), {'KOF': 3});
      final games = out.where((m) => m.seriesCode == 'KOF').toList();
      for (final g in games) {
        expect(g.teamASource?.matchCode, 'KO1');
        expect(g.teamBSource?.matchCode, 'KO3');
      }
    });

    test('later rounds still name the round, not one game', () {
      final out = expandKnockoutSeries(bracket(), {'KO1': 3});
      final ko3 = out.firstWhere((m) => m.matchCode == 'KO3');
      expect(ko3.teamASource?.matchCode, 'KO1');
    });

    test('stage of a series game is its round\'s stage', () {
      expect(cricketStageForMatch(MatchStage.knockout, 'KO1_G2'), CricketStage.semifinal);
      expect(cricketStageForMatch(MatchStage.knockout, 'KO3_G1'), CricketStage.qualifier);
      expect(cricketStageForMatch(MatchStage.knockout, 'KOF_G3'), CricketStage.finalGame);
      expect(cricketStageForMatch(MatchStage.knockout, 'QF2_G1'), CricketStage.quarterfinal);
    });
  });

  group('plan', () {
    test('series lengths round-trip and an old Best-of-3 Final plan still loads', () {
      const cfg = CricketTournamentConfig(
        seriesBestOf: {CricketStage.semifinal: 3, CricketStage.finalGame: 5},
      );
      final back = CricketTournamentConfig.fromMap(cfg.toMap());
      expect(back.bestOf(CricketStage.semifinal), 3);
      expect(back.bestOf(CricketStage.finalGame), 5);
      expect(back.bestOf(CricketStage.quarterfinal), 1);

      final old = CricketTournamentConfig.fromMap({'bestOfThreeFinal': true});
      expect(old.bestOf(CricketStage.finalGame), 3);
      expect(old.bestOfThreeFinal, isTrue);
    });

    test('only 3 and 5 are accepted from storage', () {
      final c = CricketTournamentConfig.fromMap({
        'seriesBestOf': {'semifinal': 4, 'finalGame': 7, 'quarterfinal': 3},
      });
      expect(c.seriesBestOf, {CricketStage.quarterfinal: 3});
    });

    test('match counts per stage add up to the usual totals', () {
      for (var q = 2; q <= 16; q++) {
        final total = knockoutMatchesByStage(q).values.fold<int>(0, (s, n) => s + n);
        expect(total, knockoutMatchCount(q), reason: '$q qualifiers');
      }
    });

    test('preview counts every round\'s games as a range', () {
      TournamentPreview p(int q, Map<CricketStage, int> series) => previewTournament(
            teamCount: q,
            sectionSizes: const [],
            config: CricketTournamentConfig(qualifiers: q, seriesBestOf: series),
            defaultOvers: 6,
          );
      // 4 teams: 2 semifinals + qualifier + final = 4 matches as singles.
      expect([p(4, {}).knockoutMin, p(4, {}).knockoutMax], [4, 4]);
      // Best of 3 semifinals: 2 x (2..3) + 1 + 1.
      expect([p(4, {CricketStage.semifinal: 3}).knockoutMin, p(4, {CricketStage.semifinal: 3}).knockoutMax], [6, 8]);
      // Best of 5 final: 3..5 games.
      expect([p(2, {CricketStage.finalGame: 5}).knockoutMin, p(2, {CricketStage.finalGame: 5}).knockoutMax], [3, 5]);
      // 6 teams: 2 real quarterfinals + 2 semifinals + the final = 5 rounds, all Best of 3.
      final all3 = {
        CricketStage.quarterfinal: 3,
        CricketStage.semifinal: 3,
        CricketStage.finalGame: 3,
      };
      expect([p(6, all3).knockoutMin, p(6, all3).knockoutMax], [5 * 2, 5 * 3]);
    });
  });

  group('podium and outcomes', () {
    test('a single match and a series both give a winner and loser', () {
      final single = Match(
        id: 's',
        sport: 'cricket',
        category: 'boys',
        season: '2026',
        stage: MatchStage.knockout,
        matchNumber: 1,
        label: 'Final',
        matchCode: 'KOF',
        teamA: const TeamRef(teamId: 'x', name: 'X'),
        teamB: const TeamRef(teamId: 'y', name: 'Y'),
        result: MatchResult.teamB,
        status: MatchStatus.completed,
        notifyTopic: '',
      );
      final o = knockoutOutcome('KOF', [single]);
      expect(o.winner?.teamId, 'y');
      expect(o.loser?.teamId, 'x');

      final series = knockoutOutcome('SF1', [
        game('1', 'SF1', 1, 3, result: b),
        game('2', 'SF1', 2, 3, result: b),
        game('3', 'SF1', 3, 3, seriesVoid: true),
      ]);
      expect(series.winner?.teamId, 'b');
      expect(series.loser?.teamId, 'a');
      expect(knockoutOutcome('NOPE', [single]).exists, isFalse);
      expect(knockoutOutcome('SF1', [game('1', 'SF1', 1, 3)]).decided, isFalse);
    });
  });

  group('playing a whole bracket through the real planning code', () {
    late FakeFirebaseFirestore db;
    late FirestoreService service;

    Future<List<Match>> all() => service.fetchMatches(
        sport: 'cricket', category: 'boys', season: '2026', stage: 'knockout');

    Future<void> seedBracket(Map<String, int> series, {int teams = 6}) async {
      db = FakeFirebaseFirestore();
      service = FirestoreService(firestore: db);
      final List<Match> matches = teams == 2
          ? generateKnockoutMatchesForTwo(
              twoSeeds: [for (var i = 1; i <= 2; i++) StandingRow(teamId: 't$i', teamName: 'T$i')],
              sport: 'cricket',
              category: 'boys',
              season: '2026',
            )
          : generateKnockoutMatchesGeneric(
              seeds: [
                for (var i = 1; i <= teams; i++)
                  BracketSeed(TeamRef(teamId: 't$i', name: 'T$i'), tier: 1),
              ],
              sport: 'cricket',
              category: 'boys',
              season: '2026',
            ).matches;
      await service.addMatchesBatch(expandKnockoutSeries(matches, series));
    }

    /// Finishes [m] with [r] exactly as Save Result does. Returns the problem, if any.
    Future<String?> finish(Match m, MatchResult r) async {
      final plan = await planKnockoutAdvance(service, m, scoreA: r == a ? 2 : 1, scoreB: r == a ? 1 : 2, result: r);
      if (plan.problem != null) return plan.problem;
      await service.finishCricketMatch(
        m.id,
        resultFields: {
          'status': 'completed',
          'result': r.name,
          'scoreA': r == a ? 2 : 1,
          'scoreB': r == a ? 1 : 2,
        },
        slotWrites: plan.writes,
        seriesVoids: plan.voids,
      );
      return null;
    }

    Future<String?> reopen(Match m) async {
      final plan = await planKnockoutReopen(service, m);
      if (plan.problem != null) return plan.problem;
      await service.reopenCricketMatch(m.id, clears: plan.clears, seriesVoids: plan.voids);
      return null;
    }

    Future<Match> byCode(String code) async => (await all()).firstWhere((m) => m.matchCode == code);

    /// Plays everything that can be played; the lower-numbered team always wins.
    Future<void> playAll() async {
      for (var guard = 0; guard < 200; guard++) {
        final next = (await all()).where((m) =>
            m.result == null && !m.seriesVoid && !m.teamA.isTbd && !m.teamB.isTbd).toList()
          ..sort((x, y) => x.matchNumber.compareTo(y.matchNumber));
        if (next.isEmpty) return;
        final m = next.first;
        final lowA = int.parse(m.teamA.teamId!.substring(1)) < int.parse(m.teamB.teamId!.substring(1));
        expect(await finish(m, lowA ? a : b), isNull);
      }
      fail('did not finish');
    }

    test('all games are created now, and the winner only moves on when the series is won', () async {
      await seedBracket({'SF1': 3, 'SF2': 3, 'KOF': 5});
      final games = await all();
      expect(games.where((m) => m.seriesCode == 'SF1').length, 3);
      expect(games.where((m) => m.seriesCode == 'KOF').length, 5);

      // One game won is not enough: the Final still has no team from SF1.
      final sf1g1 = await byCode('SF1_G1');
      expect(sf1g1.teamA.isTbd, isFalse); // seed 1 has a bye, so seed 1 is known
      final qf = await byCode('QF1');
      // Play QF1 so SF1's second team is known.
      expect(await finish(qf, a), isNull);
      var sf1 = await byCode('SF1_G1');
      expect(sf1.teamB.isTbd, isFalse);

      expect(await finish(sf1, a), isNull);
      var final1 = await byCode('KOF_G1');
      expect(final1.teamA.isTbd, isTrue, reason: 'one game of a Best of 3 does not decide it');

      sf1 = await byCode('SF1_G2');
      expect(await finish(sf1, a), isNull);
      final1 = await byCode('KOF_G1');
      expect(final1.teamA.teamId, sf1.teamA.teamId, reason: 'won 2-0, so the winner advances');
      // ...and every game of the Final got the same team.
      for (var i = 1; i <= 5; i++) {
        expect((await byCode('KOF_G$i')).teamA.teamId, sf1.teamA.teamId);
      }
      // Game 3 of that semifinal is no longer needed.
      expect((await byCode('SF1_G3')).seriesVoid, isTrue);
    });

    test('a whole tournament plays out and the podium reads the series', () async {
      await seedBracket({'QF1': 3, 'SF1': 3, 'SF2': 5, 'KOF': 5});
      await playAll();
      final games = await all();
      // Every game is either played or marked not needed.
      expect(games.every((m) => m.result != null || m.seriesVoid), isTrue);
      // The better seed always wins: T1 champion, T2 runner-up.
      final podium = computePodium(games)!;
      expect(podium.champion.teamId, 't1');
      expect(podium.runnerUp.teamId, 't2');
      expect(podium.semifinalists.map((t) => t.teamId).toSet(), {'t3', 't4'});
      // Best of 5 Final won 3-0: games 4 and 5 are not needed.
      expect((await byCode('KOF_G4')).seriesVoid, isTrue);
      expect((await byCode('KOF_G5')).seriesVoid, isTrue);
    });

    test('the podium waits until the series is won', () async {
      await seedBracket({'KOF': 3}, teams: 2);
      final g1 = await byCode('KOF_G1');
      expect(await finish(g1, a), isNull);
      expect(computePodium(await all()), isNull);
      expect(await finish(await byCode('KOF_G2'), a), isNull);
      expect(computePodium(await all())?.champion.teamId, 't1');
    });

    test('a level series can go to the last game', () async {
      await seedBracket({'KOF': 3}, teams: 2);
      expect(await finish(await byCode('KOF_G1'), a), isNull);
      expect(await finish(await byCode('KOF_G2'), b), isNull);
      expect((await byCode('KOF_G3')).seriesVoid, isFalse);
      expect(computePodium(await all()), isNull);
      expect(await finish(await byCode('KOF_G3'), b), isNull);
      expect(computePodium(await all())?.champion.teamId, 't2');
    });

    test('reopening a game that decided the series takes the winner back out', () async {
      await seedBracket({'SF1': 3}, teams: 5);
      // Play QF1 so SF1 is set.
      expect(await finish(await byCode('QF1'), a), isNull);
      expect(await finish(await byCode('SF1_G1'), a), isNull);
      expect(await finish(await byCode('SF1_G2'), a), isNull);
      expect((await byCode('KOF')).teamA.isTbd, isFalse);
      expect((await byCode('SF1_G3')).seriesVoid, isTrue);

      expect(await reopen(await byCode('SF1_G2')), isNull);
      expect((await byCode('KOF')).teamA.isTbd, isTrue, reason: 'the winner is taken back out');
      expect((await byCode('SF1_G3')).seriesVoid, isFalse, reason: 'game 3 is needed again');
    });

    test('reopening a game of a series that stays decided changes nothing later', () async {
      await seedBracket({'SF1': 5}, teams: 5);
      expect(await finish(await byCode('QF1'), a), isNull);
      for (var i = 1; i <= 4; i++) {
        expect(await finish(await byCode('SF1_G$i'), a), isNull);
      }
      // 4-0 up with game 5 not needed. Reopening game 4 leaves it 3-0: still won.
      expect(await reopen(await byCode('SF1_G4')), isNull);
      expect((await byCode('KOF')).teamA.isTbd, isFalse);
    });

    test('a correction that changes the winner is refused once the next round has started', () async {
      await seedBracket({'SF1': 3}, teams: 5);
      expect(await finish(await byCode('QF1'), a), isNull);
      expect(await finish(await byCode('SF1_G1'), a), isNull);
      expect(await finish(await byCode('SF1_G2'), a), isNull);
      // The Final is started.
      final f = await byCode('KOF');
      await db.collection('matches').doc(f.id).update({'status': 'live'});
      final problem = await reopen(await byCode('SF1_G2'));
      expect(problem, isNotNull);
      expect(problem, contains('already been started'));
    });

    test('editing a finished game so the series is no longer won clears the winner and brings game 3 back',
        () async {
      await seedBracket({'SF1': 3}, teams: 5);
      expect(await finish(await byCode('QF1'), a), isNull);
      expect(await finish(await byCode('SF1_G1'), a), isNull);
      expect(await finish(await byCode('SF1_G2'), a), isNull);
      expect((await byCode('KOF')).teamA.isTbd, isFalse);
      expect((await byCode('SF1_G3')).seriesVoid, isTrue);

      // The scorer saves game 2 again with the other team winning.
      expect(await finish(await byCode('SF1_G2'), b), isNull);
      expect((await byCode('KOF')).teamA.isTbd, isTrue, reason: '1-1 now, nobody has won it yet');
      expect((await byCode('SF1_G3')).seriesVoid, isFalse);

      // Game 3 decides it the other way, and the new winner moves on.
      final g1 = await byCode('SF1_G1');
      expect(await finish(await byCode('SF1_G3'), b), isNull);
      final winnerId = (await byCode('KOF')).teamA.teamId;
      expect(winnerId, g1.teamB.teamId);
    });

    test('a single-match round is untouched by all this', () async {
      await seedBracket({}, teams: 4);
      await playAll();
      final podium = computePodium(await all())!;
      expect(podium.champion.teamId, 't1');
      expect((await all()).every((m) => !m.inSeries), isTrue);
    });
  });
}
