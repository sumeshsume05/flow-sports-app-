import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flow_sports_app/core/cricket/player_stats.dart';
import 'package:flow_sports_app/screens/viewer/cricket_stats_screen.dart';
import 'package:flow_sports_app/services/firestore_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// The viewer's player leaderboards: tabs for runs / wickets / fours / sixes,
// names read live from the teams, only counted matches included.

late FakeFirebaseFirestore db;

Future<void> _team(String id, String name, List<List<String>> players) =>
    db.collection('teams').doc(id).set({
      'sport': 'cricket',
      'category': 'boys',
      'season': '2026',
      'name': name,
      'players': [
        for (final p in players) {'id': p[0], 'name': p[1], 'active': true},
      ],
    });

Future<void> _match(
  String id,
  Map<String, Map<String, int>>? stats, {
  String? resultType,
  String status = 'completed',
}) => db.collection('matches').doc(id).set({
  'sport': 'cricket',
  'category': 'boys',
  'season': '2026',
  'stage': 'league',
  'matchNumber': 1,
  'label': id,
  'matchCode': id,
  'notifyTopic': '',
  'status': status,
  'teamA': {'teamId': 'tA', 'name': 'Reds'},
  'teamB': {'teamId': 'tB', 'name': 'Blues'},
  'lineupA': ['a1', 'a2'],
  'lineupB': ['b1', 'b2'],
  'result': status == 'completed' ? 'teamA' : null,
  'resultType': ?resultType,
  'playerStats': ?stats,
});

Future<void> _open(WidgetTester tester) async {
  tester.view.physicalSize = const Size(822, 2400);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: CricketStatsScreen(
        sport: 'cricket',
        category: 'boys',
        season: '2026',
        service: FirestoreService(firestore: db),
      ),
    ),
  );
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 400));
  }
}

void main() {
  setUp(() async {
    db = FakeFirebaseFirestore();
    await _team('tA', 'Reds', [
      ['a1', 'Ravi'],
      ['a2', 'Anil'],
    ]);
    await _team('tB', 'Blues', [
      ['b1', 'Bala'],
      ['b2', 'Babu'],
    ]);
  });

  testWidgets('empty state before any match has stats', (tester) async {
    await _match('m1', null);
    await _open(tester);
    expect(find.textContaining('No player stats yet'), findsOneWidget);
  });

  testWidgets(
    'runs board ranks players with their team; other tabs rank wickets, fours and sixes',
    (tester) async {
      await _match('m1', {
        'a1': {
          StatKey.runs: 40,
          StatKey.balls: 20,
          StatKey.fours: 3,
          StatKey.sixes: 2,
        },
        'a2': {StatKey.runs: 12, StatKey.balls: 10, StatKey.fours: 1},
        'b1': {
          StatKey.wickets: 3,
          StatKey.bowlBalls: 12,
          StatKey.runsConceded: 20,
        },
        'b2': {StatKey.runs: 25, StatKey.balls: 15, StatKey.fours: 5},
      });
      await _match('m2', {
        'a1': {StatKey.runs: 10, StatKey.balls: 8},
      });
      await _open(tester);

      // Runs: Ravi 50, Bala's teammate Babu 25, Anil 12; Bala only bowled.
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('stat-value-0'))).data,
        '50',
      );
      expect(find.text('Ravi'), findsOneWidget);
      expect(find.textContaining('Reds · 2 matches'), findsOneWidget);
      expect(find.text('Babu'), findsOneWidget);
      expect(find.text('Bala'), findsNothing);

      await tester.tap(find.text('Wickets'));
      await tester.pumpAndSettle();
      expect(find.text('Bala'), findsOneWidget);
      expect(find.textContaining('Econ 10.0'), findsOneWidget);

      await tester.tap(find.text('Fours'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('stat-value-0'))).data,
        '5',
      ); // Babu
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('stat-value-1'))).data,
        '3',
      ); // Ravi

      await tester.tap(find.text('Sixes'));
      await tester.pumpAndSettle();
      expect(find.text('Ravi'), findsOneWidget);
      expect(find.byKey(const ValueKey('stat-value-1')), findsNothing);
    },
  );

  testWidgets('walkovers and live matches add nothing', (tester) async {
    await _match('w', {
      'a1': {StatKey.runs: 99, StatKey.balls: 1},
    }, resultType: 'walkover');
    await _match('l', {
      'a1': {StatKey.runs: 77, StatKey.balls: 1},
    }, status: 'live');
    await _open(tester);
    expect(find.textContaining('No player stats yet'), findsOneWidget);
  });

  testWidgets('a renamed player shows the new name with nothing rewritten', (
    tester,
  ) async {
    await _match('m1', {
      'a1': {StatKey.runs: 5, StatKey.balls: 4},
    });
    await db.collection('teams').doc('tA').update({
      'players': [
        {'id': 'a1', 'name': 'Ravindra', 'active': true},
        {'id': 'a2', 'name': 'Anil', 'active': true},
      ],
    });
    await _open(tester);
    expect(find.text('Ravindra'), findsOneWidget);
    expect(find.text('Ravi'), findsNothing);
  });
}
