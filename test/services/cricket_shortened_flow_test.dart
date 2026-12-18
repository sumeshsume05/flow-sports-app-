import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flow_sports_app/core/cricket/cricket_event.dart';
import 'package:flow_sports_app/core/cricket/cricket_rules.dart';
import 'package:flow_sports_app/core/cricket/cricket_table.dart';
import 'package:flow_sports_app/core/cricket/match_scoring.dart';
import 'package:flow_sports_app/models/match.dart';
import 'package:flow_sports_app/models/player.dart';
import 'package:flow_sports_app/screens/admin/cricket_scoring/scoring_controller.dart';
import 'package:flow_sports_app/services/firestore_service.dart';
import 'package:flutter_test/flutter_test.dart';

// "Shorten match": the controller changes an innings' overs / target, the match
// doc and the replay follow, bad requests are refused, and the saved result and
// the points-table quota use the revised numbers.

const _rules = CricketRules(
  overs: 2,
  lastManStands: false,
  maxOversPerBowler: null,
  allowedWickets: CricketRules.allWickets,
);

late FakeFirebaseFirestore db;
late FirestoreService service;

List<Map<String, dynamic>> _players(String p) =>
    [for (var i = 1; i <= 4; i++) Player(id: '$p$i', name: '${p.toUpperCase()}$i').toMap()];

Future<CricketScoringController> _open() async {
  final c = CricketScoringController('m1', service: service);
  await pumpEventQueue();
  return c;
}

Future<Map<String, dynamic>> _match() async => (await db.collection('matches').doc('m1').get()).data()!;

Future<void> _add(CricketScoringController c, CricketEvent Function(int seq) build) async {
  await c.addBall(build);
  await pumpEventQueue();
}

const _open0 = InningsStart(strikerId: 'a1', nonStrikerId: 'a2');
const _open1 = InningsStart(strikerId: 'b1', nonStrikerId: 'b2');

void main() {
  setUp(() async {
    db = FakeFirebaseFirestore();
    service = FirestoreService(firestore: db);
    for (final t in [('tA', 'Reds', 'a'), ('tB', 'Blues', 'b')]) {
      await db.collection('teams').doc(t.$1).set({
        'sport': 'cricket', 'category': 'boys', 'season': '2026', 'name': t.$2, 'players': _players(t.$3),
      });
    }
    await db.collection('matches').doc('m1').set({
      'sport': 'cricket', 'category': 'boys', 'season': '2026', 'stage': 'league', 'matchNumber': 1,
      'label': 'Match 1', 'matchCode': 'L1', 'status': 'upcoming', 'notifyTopic': '',
      'teamA': {'teamId': 'tA', 'name': 'Reds'}, 'teamB': {'teamId': 'tB', 'name': 'Blues'},
      'rules': _rules.toMap(),
      'lineupA': ['a1', 'a2', 'a3', 'a4'],
      'lineupB': ['b1', 'b2', 'b3', 'b4'],
      'toss': {'winner': 'A', 'elected': 'bat'},
    });
  });

  test('shortening the first innings is stored and the innings then ends on the new overs', () async {
    final c = await _open();
    await c.startInnings(_open0);
    await pumpEventQueue();
    expect(await c.reviseInnings(0, maxOvers: 1), isNull);
    await pumpEventQueue();
    expect(((await _match())['innings'] as List).first['maxOvers'], 1);
    for (var i = 0; i < 6; i++) {
      await _add(c, (s) => CricketEvent.bat(s, 'b1', 2));
    }
    expect(c.state!.phase, ScoringPhase.awaitingInnings);
    expect(c.state!.innings.first.result.endReason, isNotNull);
    c.dispose();
  });

  test('going back to the rules\' overs stores no revision', () async {
    final c = await _open();
    await c.startInnings(_open0);
    await pumpEventQueue();
    await c.reviseInnings(0, maxOvers: 1);
    await pumpEventQueue();
    expect(await c.reviseInnings(0, maxOvers: 2), isNull); // 2 = the rules' overs
    await pumpEventQueue();
    expect(((await _match())['innings'] as List).first['maxOvers'], isNull);
    c.dispose();
  });

  test('refuses what makes no sense, and writes nothing', () async {
    final c = await _open();
    // nothing started yet
    expect(await c.reviseInnings(0, maxOvers: 1), contains('started'));
    await c.startInnings(_open0);
    await pumpEventQueue();
    for (var i = 0; i < 8; i++) {
      await _add(c, (s) => CricketEvent.bat(s, i < 6 ? 'b1' : 'b2', 1));
    }
    expect(await c.reviseInnings(0, maxOvers: 3), contains('between 1 and 2'));
    expect(await c.reviseInnings(0, maxOvers: 0), contains('between 1 and 2'));
    expect(await c.reviseInnings(0, maxOvers: 1), contains('already has 8 balls'));
    expect(await c.reviseInnings(0, target: 9), contains('chase'));
    expect(await c.reviseInnings(5, maxOvers: 1), contains('started'));
    expect(((await _match())['innings'] as List).first['maxOvers'], isNull);
    c.dispose();
  });

  test('a finished match has to be reopened before it can be shortened', () async {
    final c = await _open();
    await c.startInnings(_open0);
    await pumpEventQueue();
    await c.reviseInnings(0, maxOvers: 1);
    await pumpEventQueue();
    for (var i = 0; i < 6; i++) {
      await _add(c, (s) => CricketEvent.bat(s, 'b1', 1));
    }
    await c.startInnings(_open1.copyWith(maxOvers: 1));
    await pumpEventQueue();
    for (var i = 0; i < 6; i++) {
      await _add(c, (s) => CricketEvent.dot(s, 'a1'));
    }
    expect(await c.finish(), isNull);
    await pumpEventQueue();
    expect(await c.reviseInnings(1, target: 3), contains('Reopen'));
    c.dispose();
  });

  test('a revised target mid-chase changes the live target, and "back to normal" restores it', () async {
    final c = await _open();
    await c.startInnings(_open0);
    await pumpEventQueue();
    for (var i = 0; i < 12; i++) {
      await _add(c, (s) => CricketEvent.bat(s, i < 6 ? 'b1' : 'b2', 2));
    }
    await c.startInnings(_open1);
    await pumpEventQueue();
    expect(c.state!.current!.result.setup.target, 25);
    for (var i = 0; i < 3; i++) {
      await _add(c, (s) => CricketEvent.bat(s, 'a1', 1));
    }
    expect(await c.reviseInnings(1, maxOvers: 1, target: 8), isNull);
    await pumpEventQueue();
    expect(c.state!.current!.result.setup.target, 8);
    expect(c.state!.current!.result.maxBalls, 6);
    var chase = ((await _match())['innings'] as List)[1] as Map;
    expect([chase['maxOvers'], chase['target']], [1, 8]);
    expect((await _match())['summaryText'], contains('need 5 runs in 3 balls'));

    expect(await c.reviseInnings(1, clearOvers: true, clearTarget: true), isNull);
    await pumpEventQueue();
    expect(c.state!.current!.result.setup.target, 25);
    chase = ((await _match())['innings'] as List)[1] as Map;
    expect([chase['maxOvers'], chase['target']], [null, null]);
    c.dispose();
  });

  test('a whole shortened match: result text, saved scores, and the points-table quota', () async {
    final c = await _open();
    await c.startInnings(_open0);
    await pumpEventQueue();
    await c.reviseInnings(0, maxOvers: 1);
    await pumpEventQueue();
    for (var i = 0; i < 6; i++) {
      await _add(c, (s) => CricketEvent.bat(s, 'b1', 2)); // 12 runs
    }
    await c.startInnings(_open1.copyWith(maxOvers: 1, target: 9));
    await pumpEventQueue();
    await _add(c, (s) => CricketEvent.bat(s, 'a1', 6, boundary: Boundary.six));
    await _add(c, (s) => CricketEvent.bat(s, 'a1', 4, boundary: Boundary.four));
    expect(c.state!.phase, ScoringPhase.finished);
    expect(await c.finish(), isNull);
    await pumpEventQueue();
    final m = await _match();
    expect(m['resultText'], 'Blues won by 3 wickets (4 balls left, revised target)');
    expect([m['scoreA'], m['scoreB'], m['result']], [12, 10, 'teamB']);

    final parsed = Match.fromFirestore(await db.collection('matches').doc('m1').get());
    final summary = summaryOfMatch(parsed)!;
    // Both sides' quota is the revised 1 over (6 balls), not the rules' 2 overs.
    expect([summary.quotaBallsA, summary.quotaBallsB], [6, 6]);
    c.dispose();
  });
}
