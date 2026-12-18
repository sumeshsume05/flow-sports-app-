import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flow_sports_app/core/cricket/cricket_event.dart';
import 'package:flow_sports_app/core/cricket/cricket_rules.dart';
import 'package:flow_sports_app/core/cricket/cricket_toss.dart';
import 'package:flow_sports_app/core/cricket/match_scoring.dart';
import 'package:flow_sports_app/core/cricket/player_stats.dart';
import 'package:flow_sports_app/models/match.dart';
import 'package:flutter_test/flutter_test.dart';

// Player leaderboards: each finished match stores every player's line; the
// boards add those lines up. Only the two main innings count.

const _rules = CricketRules(
  overs: 1,
  lastManStands: false,
  maxOversPerBowler: null,
  allowedWickets: CricketRules.allWickets,
);
const _lineupA = ['a1', 'a2', 'a3', 'a4'];
const _lineupB = ['b1', 'b2', 'b3', 'b4'];
const _toss = CricketToss(winner: 'A', elected: 'bat');
const _openA = InningsStart(strikerId: 'a1', nonStrikerId: 'a2');
const _openB = InningsStart(strikerId: 'b1', nonStrikerId: 'b2');

List<LoggedEvent> _over(int innings, int seq, String bowler, List<int> runs) =>
    [
      for (var i = 0; i < runs.length; i++)
        LoggedEvent(
          innings,
          runs[i] == 0
              ? CricketEvent.dot(seq + i, bowler)
              : CricketEvent.bat(
                  seq + i,
                  bowler,
                  runs[i],
                  boundary: runs[i] == 4
                      ? Boundary.four
                      : runs[i] == 6
                      ? Boundary.six
                      : Boundary.none,
                ),
        ),
    ];

MatchScoringState _derive(
  List<InningsStart> starts,
  List<LoggedEvent> events,
) => deriveMatchState(
  rules: _rules,
  lineupA: _lineupA,
  lineupB: _lineupB,
  toss: _toss,
  starts: starts,
  events: events,
  nameA: 'Reds',
  nameB: 'Blues',
  knockout: true,
);

Future<Match> _load(String id, Map<String, dynamic> data) async {
  final db = FakeFirebaseFirestore();
  await db.collection('matches').doc(id).set(data);
  return Match.fromFirestore(await db.collection('matches').doc(id).get());
}

Future<Match> _match(
  String id,
  Map<String, Map<String, int>>? stats, {
  String? resultType,
  MatchStatus status = MatchStatus.completed,
  MatchResult? result = MatchResult.teamA,
}) {
  return _load(id, {
    'sport': 'cricket',
    'category': 'boys',
    'season': '2026',
    'stage': 'league',
    'matchNumber': 1,
    'label': 'M',
    'matchCode': 'L$id',
    'teamA': {'teamId': 'tA', 'name': 'Reds'},
    'teamB': {'teamId': 'tB', 'name': 'Blues'},
    'status': status.name,
    'result': result?.name,
    'lineupA': _lineupA,
    'lineupB': _lineupB,
    'resultType': ?resultType,
    'playerStats': ?stats,
  });
}

void main() {
  group('playerStatsFromState', () {
    // Reds: a1 4, a2 6 then 1,1,1,1 (a1 faces odd, so check by totals below).
    final main = [
      ..._over(0, 1, 'b1', [4, 6, 0, 1, 1, 2]),
      ..._over(1, 7, 'a1', [1, 1, 1, 1, 1, 1]),
    ];

    test('adds up each batter and bowler of the two main innings', () {
      final s = _derive([_openA, _openB], main);
      final stats = playerStatsFromState(s);
      final batting = stats['a1']!;
      final other = stats['a2']!;
      expect((batting[StatKey.runs] ?? 0) + (other[StatKey.runs] ?? 0), 14);
      expect((batting[StatKey.balls] ?? 0) + (other[StatKey.balls] ?? 0), 6);
      expect((batting[StatKey.fours] ?? 0) + (other[StatKey.fours] ?? 0), 1);
      expect((batting[StatKey.sixes] ?? 0) + (other[StatKey.sixes] ?? 0), 1);
      // b1 bowled the whole first over: 6 balls, 14 runs, no wicket.
      expect(stats['b1']![StatKey.bowlBalls], 6);
      expect(stats['b1']![StatKey.runsConceded], 14);
      expect(stats['b1']![StatKey.wickets], 0);
      // a1 bowled the chase: 6 balls, 6 runs.
      expect(stats['a1']![StatKey.bowlBalls], 6);
      expect(stats['a1']![StatKey.runsConceded], 6);
    });

    test('a player who never batted or bowled is not listed', () {
      final stats = playerStatsFromState(_derive([_openA, _openB], main));
      expect(stats.containsKey('a3'), isFalse);
      expect(stats.containsKey('b4'), isFalse);
    });

    test('a wicket is credited to the bowler', () {
      final s = _derive(
        [_openA],
        [
          const LoggedEvent(
            0,
            CricketEvent.wicketBall(
              1,
              'b1',
              Wicket(
                kind: WicketKind.bowled,
                outBatterId: 'a1',
                newBatterId: 'a3',
              ),
            ),
          ),
        ],
      );
      final stats = playerStatsFromState(s);
      expect(stats['b1']![StatKey.wickets], 1);
      expect(stats['a1']![StatKey.balls], 1);
      expect(stats['a1']![StatKey.runs], 0);
    });

    test('super-over runs and wickets are NOT counted', () {
      final tied = [
        ..._over(0, 1, 'b1', [1, 1, 1, 1, 1, 1]),
        ..._over(1, 7, 'a1', [1, 1, 1, 1, 1, 1]),
      ];
      final plain = playerStatsFromState(_derive([_openA, _openB], tied));
      final withSuper = playerStatsFromState(
        _derive(
          [_openA, _openB, _openB],
          [
            ...tied,
            ..._over(2, 13, 'a1', [6]),
          ],
        ),
      );
      expect(withSuper, plain);
    });
  });

  group('computePlayerTotals', () {
    test('sums across matches and counts matches played', () async {
      final totals = computePlayerTotals([
        await _match('1', {
          'a1': {
            StatKey.runs: 30,
            StatKey.balls: 20,
            StatKey.fours: 3,
            StatKey.sixes: 1,
          },
          'b1': {
            StatKey.wickets: 2,
            StatKey.bowlBalls: 12,
            StatKey.runsConceded: 18,
          },
        }),
        await _match('2', {
          'a1': {StatKey.runs: 12, StatKey.balls: 10, StatKey.fours: 1},
          'a1x': {StatKey.runs: 5},
        }),
      ]);
      final a1 = totals['a1']!;
      expect(
        (a1.matches, a1.runs, a1.balls, a1.fours, a1.sixes),
        (2, 42, 30, 4, 1),
      );
      expect(a1.teamId, 'tA');
      expect(totals['b1']!.teamId, 'tB');
      expect(totals['b1']!.economy, 9.0);
      expect(totals['a1']!.strikeRate, closeTo(140, 0.001));
    });

    test(
      'walkovers, no-results, unfinished and pre-stats matches are left out',
      () async {
        final line = {
          'a1': {StatKey.runs: 50, StatKey.balls: 10},
        };
        final totals = computePlayerTotals([
          await _match('w', line, resultType: ResultType.walkover),
          await _match(
            'n',
            line,
            resultType: ResultType.noResult,
            result: MatchResult.tie,
          ),
          await _match('live', line, status: MatchStatus.live, result: null),
          await _match('old', null),
          await _match('empty', {}),
        ]);
        expect(totals, isEmpty);
      },
    );

    test(
      'a not-needed series game is left out even if it carries stats',
      () async {
        final m = await _load('v', {
          'sport': 'cricket',
          'category': 'boys',
          'season': '2026',
          'stage': 'knockout',
          'matchNumber': 1,
          'label': 'M',
          'matchCode': 'SF1_G3',
          'teamA': {'teamId': 'tA', 'name': 'Reds'},
          'teamB': {'teamId': 'tB', 'name': 'Blues'},
          'status': 'completed',
          'result': 'teamA',
          'seriesVoid': true,
          'playerStats': {
            'a1': {StatKey.runs: 9, StatKey.balls: 5},
          },
        });
        expect(computePlayerTotals([m]), isEmpty);
      },
    );
  });

  group('leaderboard', () {
    PlayerTotals p(
      String id, {
      int runs = 0,
      int balls = 0,
      int fours = 0,
      int sixes = 0,
      int wickets = 0,
      int bowl = 0,
      int conceded = 0,
    }) {
      return PlayerTotals(id, 'tA')
        ..runs = runs
        ..balls = balls
        ..fours = fours
        ..sixes = sixes
        ..wickets = wickets
        ..bowlBalls = bowl
        ..runsConceded = conceded;
    }

    test('runs: most first, fewer balls faced wins a tie', () {
      final rows = leaderboard([
        p('slow', runs: 40, balls: 30),
        p('fast', runs: 40, balls: 20),
        p('top', runs: 60, balls: 50),
      ], LeaderboardKind.runs);
      expect(rows.map((r) => r.id), ['top', 'fast', 'slow']);
    });

    test('a batter who faced a ball but scored 0 is listed on runs; a bowler-only player is not', () {
      final rows = leaderboard([
        p('duck', balls: 1),
        p('bowler', wickets: 2, bowl: 6, conceded: 4),
      ], LeaderboardKind.runs);
      expect(rows.map((r) => r.id), ['duck']);
    });

    test('wickets: most first, lower economy wins a tie, zero-wicket bowlers are not listed', () {
      final rows = leaderboard([
        p('exp', wickets: 3, bowl: 12, conceded: 30),
        p('tidy', wickets: 3, bowl: 12, conceded: 18),
        p('none', wickets: 0, bowl: 12, conceded: 5),
        p('best', wickets: 5, bowl: 18, conceded: 40),
      ], LeaderboardKind.wickets);
      expect(rows.map((r) => r.id), ['best', 'tidy', 'exp']);
    });

    test(
      'fours and sixes: most first, more runs wins a tie; zero is not listed',
      () {
        final all = [
          p('x', fours: 4, runs: 20),
          p('y', fours: 4, runs: 35),
          p('z', fours: 0, sixes: 2, runs: 12),
        ];
        expect(leaderboard(all, LeaderboardKind.fours).map((r) => r.id), [
          'y',
          'x',
        ]);
        expect(leaderboard(all, LeaderboardKind.sixes).map((r) => r.id), ['z']);
      },
    );

    test('limit trims the list', () {
      final all = [
        for (var i = 1; i <= 5; i++) p('p$i', runs: i * 10, balls: 10),
      ];
      expect(
        leaderboard(all, LeaderboardKind.runs, limit: 3).map((r) => r.id),
        ['p5', 'p4', 'p3'],
      );
    });
  });
}
