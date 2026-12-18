import 'package:flow_sports_app/core/cricket/cricket_event.dart';
import 'package:flow_sports_app/core/cricket/cricket_rules.dart';
import 'package:flow_sports_app/core/cricket/cricket_toss.dart';
import 'package:flow_sports_app/core/cricket/innings_replay.dart';
import 'package:flow_sports_app/core/cricket/match_result.dart';
import 'package:flow_sports_app/core/cricket/match_scoring.dart';
import 'package:flutter_test/flutter_test.dart';

// A match cut short (rain, time up): the admin sets the overs and, for the
// chase, the target. The result, the chase text and the innings end all follow.

const _rules = CricketRules(
  overs: 2,
  lastManStands: false,
  maxOversPerBowler: null,
  allowedWickets: CricketRules.allWickets,
);
const _lineupA = ['a1', 'a2', 'a3', 'a4'];
const _lineupB = ['b1', 'b2', 'b3', 'b4'];
const _toss = CricketToss(winner: 'A', elected: 'bat'); // Reds (A) bat first

const _open0 = InningsStart(strikerId: 'a1', nonStrikerId: 'a2');
const _open1 = InningsStart(strikerId: 'b1', nonStrikerId: 'b2');

List<LoggedEvent> _balls(int innings, int seq, String bowler, List<int> runs) => [
      for (var i = 0; i < runs.length; i++)
        LoggedEvent(
          innings,
          runs[i] == 0
              ? CricketEvent.dot(seq + i, bowler)
              : CricketEvent.bat(seq + i, bowler, runs[i],
                  boundary: runs[i] == 4
                      ? Boundary.four
                      : runs[i] == 6
                          ? Boundary.six
                          : Boundary.none),
        ),
    ];

MatchScoringState _derive(List<InningsStart> starts, List<LoggedEvent> events, {bool knockout = false}) =>
    deriveMatchState(
      rules: _rules,
      lineupA: _lineupA,
      lineupB: _lineupB,
      toss: _toss,
      starts: starts,
      events: events,
      nameA: 'Reds',
      nameB: 'Blues',
      knockout: knockout,
    );

/// Reds bat both overs, 2 a ball: 24 runs (so the normal target is 25).
List<LoggedEvent> _redsInnings() => [
      ..._balls(0, 1, 'b1', [2, 2, 2, 2, 2, 2]),
      ..._balls(0, 7, 'b2', [2, 2, 2, 2, 2, 2]),
    ];

void main() {
  group('a hand-set target', () {
    test('the chase wins as soon as it reaches the revised target, and says so', () {
      final s = _derive(
        [_open0, _open1.copyWith(maxOvers: 1, target: 10)],
        [..._redsInnings(), ..._balls(1, 13, 'a1', [2, 2, 2, 2, 2])],
      );
      expect(s.phase, ScoringPhase.finished);
      expect(s.innings[1].result.endReason, InningsEnd.targetReached);
      expect(s.result!.winner, CricketWinner.teamB);
      expect(s.result!.text, 'Blues won by 3 wickets (1 ball left, revised target)');
    });

    test('falling short of the revised target loses by the gap to (target - 1)', () {
      final s = _derive(
        [_open0, _open1.copyWith(maxOvers: 1, target: 10)],
        [..._redsInnings(), ..._balls(1, 13, 'a1', [1, 1, 1, 1, 1, 1])],
      );
      expect(s.result!.winner, CricketWinner.teamA);
      expect(s.result!.text, 'Reds won by 3 runs (revised target)'); // 9 - 6
    });

    test('finishing exactly one short of the target is a tie', () {
      final s = _derive(
        [_open0, _open1.copyWith(maxOvers: 1, target: 10)],
        [..._redsInnings(), ..._balls(1, 13, 'a1', [3, 3, 3, 0, 0, 0])],
      );
      expect(s.result!.winner, CricketWinner.tie);
      expect(s.result!.text, 'Match tied (revised target)');
    });

    test('a tied knockout with a revised target still goes to a super over', () {
      final s = _derive(
        [_open0, _open1.copyWith(maxOvers: 1, target: 10)],
        [..._redsInnings(), ..._balls(1, 13, 'a1', [3, 3, 3, 0, 0, 0])],
        knockout: true,
      );
      expect(s.phase, ScoringPhase.awaitingInnings);
      expect(s.superOverNext, isTrue);
    });

    test('the live chase text uses the revised target and overs', () {
      final s = _derive(
        [_open0, _open1.copyWith(maxOvers: 1, target: 10)],
        [..._redsInnings(), ..._balls(1, 13, 'a1', [2, 1])],
      );
      expect(s.phase, ScoringPhase.scoring);
      expect(chaseText(s.current!.result, 'Blues'), 'Blues need 7 runs in 4 balls');
    });
  });

  group('shortened overs only', () {
    test('a chase cut to 1 over keeps the normal target and the result says "shortened match"', () {
      final s = _derive(
        [_open0, _open1.copyWith(maxOvers: 1)],
        [..._redsInnings(), ..._balls(1, 13, 'a1', [3, 3, 3, 3, 3, 3])],
      );
      expect(s.result!.text, 'Reds won by 6 runs (shortened match)'); // 24 − 18
    });

    test('a shortened first innings ends after its revised overs', () {
      final s = _derive([_open0.copyWith(maxOvers: 1)], _balls(0, 1, 'b1', [1, 1, 1, 1, 1, 1]));
      expect(s.phase, ScoringPhase.awaitingInnings);
      expect(s.nextInningsIndex, 1);
      expect(s.innings.first.result.endReason, InningsEnd.oversDone);
    });

    test('a normal match has no label and the same target as before', () {
      final s = _derive(
        [_open0, _open1],
        [..._redsInnings(), ..._balls(1, 13, 'a1', [1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1])],
      );
      expect(s.innings[1].result.setup.target, 25);
      expect(s.result!.text, 'Reds won by 12 runs');
    });
  });

  group('storage', () {
    test('overs and target survive the match-doc round trip', () {
      final rec = InningsRecord(batting: 'B', start: _open1.copyWith(maxOvers: 1, target: 10));
      final back = InningsRecord.fromMap(rec.toMap());
      expect([back.start.maxOvers, back.start.target], [1, 10]);
      final plain = InningsRecord.fromMap(InningsRecord(batting: 'A', start: _open0).toMap());
      expect([plain.start.maxOvers, plain.start.target], [null, null]);
    });

    test('copyWith can clear a revision', () {
      final s = _open1.copyWith(maxOvers: 1, target: 10);
      final cleared = s.copyWith(clearOvers: true, clearTarget: true);
      expect([cleared.maxOvers, cleared.target], [null, null]);
      expect(s.copyWith(target: 12).maxOvers, 1);
    });
  });

  test('a target set on a super-over innings is ignored: the chase target is runs + 1', () {
    final main = [
      ..._balls(0, 1, 'b1', [1, 1, 1, 1, 1, 1]),
      ..._balls(0, 7, 'b2', [1, 1, 1, 1, 1, 1]),
      ..._balls(1, 13, 'a1', [1, 1, 1, 1, 1, 1]),
      ..._balls(1, 19, 'a2', [1, 1, 1, 1, 1, 1]),
    ];
    final s = _derive(
      [_open0, _open1, _open1, _open0.copyWith(target: 99)],
      [...main, ..._balls(2, 25, 'a1', [1, 1, 1, 1, 1, 1])],
      knockout: true,
    );
    expect(s.innings.length, 4);
    expect(s.innings[3].result.setup.target, 7);
  });
}
