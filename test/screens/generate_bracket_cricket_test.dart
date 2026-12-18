import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flow_sports_app/screens/admin/generate_bracket_screen.dart';
import 'package:flow_sports_app/services/firestore_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Generate Bracket for cricket: the Tournament Plan drives the shape, the
// seed order is confirmed on screen, and the fixed 2/3/4 and 2x2 shapes are
// unchanged. Against an in-memory Firestore, on phone-sized screens.

late FakeFirebaseFirestore db;

Future<void> _seed({
  required List<(String, String?)> teams, // name, section
  required Map<String, dynamic> plan,
  String sport = 'cricket',
}) async {
  db = FakeFirebaseFirestore();
  for (var i = 0; i < teams.length; i++) {
    await db.collection('teams').doc('t${i + 1}').set({
      'sport': sport,
      'category': 'boys',
      'season': '2026',
      'name': teams[i].$1,
      'section': teams[i].$2,
    });
  }
  if (sport == 'cricket') {
    await db.collection('config').doc('cricketPlan_boys_2026').set(plan);
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _pump(WidgetTester tester, Size size, {String sport = 'cricket'}) async {
  tester.view.physicalSize = size * 2;
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: GenerateBracketScreen(
        sport: sport, category: 'boys', season: '2026', service: FirestoreService(firestore: db)),
  ));
  await _settle(tester);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  // A closing dialog can still be fading out when the next one opens.
  final f = finder.last;
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await _settle(tester);
}

Future<List<Map<String, dynamic>>> _knockout(WidgetTester tester) async => (await tester.runAsync(() async {
      final snap = await db.collection('matches').where('stage', isEqualTo: 'knockout').get();
      final docs = [for (final d in snap.docs) d.data()];
      docs.sort((a, b) => (a['matchNumber'] as int).compareTo(b['matchNumber'] as int));
      return docs;
    }))!;

List<(String, String?)> _flat(int n) => [for (var i = 1; i <= n; i++) ('Team $i', null)];

/// Runs the three confirmations Generate Bracket asks for on an unplayed league.
Future<void> _generate(WidgetTester tester) async {
  await _tap(tester, find.text('Generate Bracket'));
  if (find.text("The league isn't finished").evaluate().isNotEmpty) {
    await _tap(tester, find.text('Generate anyway'));
  }
  // One "still tied" question per section whose last place is level.
  for (var i = 0; i < 5 && find.text('Teams are still tied').evaluate().isNotEmpty; i++) {
    await _tap(tester, find.text('Generate Anyway'));
  }
  if (find.text('Confirm the seed order').evaluate().isNotEmpty) {
    await _tap(tester, find.text('Use this order'));
  }
}

void main() {
  for (final size in const [Size(411, 869), Size(360, 640)]) {
    group('on ${size.width.toInt()}x${size.height.toInt()}', () {
      testWidgets('6 flat qualifiers from the plan: no picker, seeds 1 and 2 get a bye', (tester) async {
        await _seed(teams: _flat(6), plan: {'qualifiers': 6, 'sections': 1});
        await _pump(tester, size);
        expect(find.text('From your Tournament Plan'), findsOneWidget);
        expect(find.textContaining('6 teams qualify'), findsOneWidget);
        // Badminton's pickers are not shown for cricket.
        expect(find.text('Teams qualifying to the knockout stage'), findsNothing);
        expect(find.text('Final format'), findsNothing);

        await _generate(tester);
        final ko = await _knockout(tester);
        expect(ko.map((m) => m['matchCode']), ['QF1', 'QF2', 'SF1', 'SF2', 'KOF']);
        // The two bye seeds are named in the Semifinals straight away.
        final sf = ko.where((m) => (m['matchCode'] as String).startsWith('SF'));
        final named = [for (final m in sf) ...[(m['teamA'] as Map)['name'], (m['teamB'] as Map)['name']]];
        expect(named.whereType<String>().length, 2);
        expect(find.textContaining('Bye to the next round'), findsOneWidget);
      });

      testWidgets('an old plan with a Best of 3 Final still makes all 3 games up front', (tester) async {
        await _seed(teams: _flat(5), plan: {'qualifiers': 5, 'sections': 1, 'bestOfThreeFinal': true});
        await _pump(tester, size);
        expect(find.textContaining('Best of 3'), findsOneWidget);
        await _generate(tester);
        final ko = await _knockout(tester);
        expect(ko.map((m) => m['matchCode']).toList(),
            ['QF1', 'SF1', 'SF2', 'KOF_G1', 'KOF_G2', 'KOF_G3']);
        expect(ko.last['seriesCode'], 'KOF');
        expect(ko.last['seriesBestOf'], 3);
      });

      testWidgets('plan series: Best of 3 Semifinals and a Best of 5 Final', (tester) async {
        await _seed(teams: _flat(5), plan: {
          'qualifiers': 5,
          'sections': 1,
          'seriesBestOf': {'semifinal': 3, 'finalGame': 5},
        });
        await _pump(tester, size);
        expect(find.textContaining('Semifinal Best of 3, Final Best of 5'), findsOneWidget);
        await _generate(tester);
        final codes = (await _knockout(tester)).map((m) => m['matchCode']).toList();
        expect(codes, [
          'QF1',
          'SF1_G1', 'SF1_G2', 'SF1_G3',
          'SF2_G1', 'SF2_G2', 'SF2_G3',
          'KOF_G1', 'KOF_G2', 'KOF_G3', 'KOF_G4', 'KOF_G5',
        ]);
      });

      testWidgets('3 sections of 2 with 1 wildcard: seed list, then a 5-team bracket', (tester) async {
        await _seed(
          teams: [
            for (final s in ['A', 'B', 'C'])
              for (var i = 1; i <= 3; i++) ('$s$i', s),
          ],
          plan: {'sections': 3, 'qualifiers': 1, 'wildcards': 1},
        );
        await _pump(tester, size);
        expect(find.text('Knockout seed order'), findsOneWidget);
        expect(find.textContaining('NOT QUALIFYING'), findsOneWidget);
        await _generate(tester);
        // 3 winners + 1 wildcard = 4 teams: the 4-team page playoff, unchanged.
        final codes = (await _knockout(tester)).map((m) => m['matchCode']).toList();
        expect(codes, ['KO1', 'KO2', 'KO3', 'KOF']);
      });

      testWidgets('2 sections of 3, 3 qualifiers each: 6 teams, byes, same-section kept apart',
          (tester) async {
        await _seed(
          teams: [
            for (final s in ['A', 'B'])
              for (var i = 1; i <= 3; i++) ('$s$i', s),
          ],
          plan: {'sections': 2, 'qualifiers': 3},
        );
        await _pump(tester, size);
        // Each section is ordered on its own; no flat-bracket wording, and with no
        // wildcards in the plan nobody is listed as a wildcard candidate.
        expect(find.text("Confirm this section's order (best first):"), findsNWidgets(2));
        expect(find.textContaining('Seed 1 gets a bye'), findsNothing);
        expect(find.textContaining('NOT QUALIFYING'), findsNothing);
        await _generate(tester);
        final ko = await _knockout(tester);
        expect(ko.map((m) => m['matchCode']), ['QF1', 'QF2', 'SF1', 'SF2', 'KOF']);
        String section(Map m, String slot) => ((m[slot] as Map)['name'] as String).substring(0, 1);
        for (final m in ko.where((m) => (m['matchCode'] as String).startsWith('QF'))) {
          expect(section(m, 'teamA'), isNot(section(m, 'teamB')));
        }
      });

      testWidgets('2 sections x 2 qualifiers stays the fixed page playoff', (tester) async {
        await _seed(
          teams: [
            for (final s in ['A', 'B'])
              for (var i = 1; i <= 2; i++) ('$s$i', s),
          ],
          plan: {'sections': 2, 'qualifiers': 2},
        );
        await _pump(tester, size);
        expect(find.text('Knockout seed order'), findsNothing);
        await _generate(tester);
        final codes = (await _knockout(tester)).map((m) => m['matchCode']).toList();
        expect(codes, ['KO1', 'KO2', 'KO3', 'KOF']);
      });

      testWidgets('4 flat qualifiers stay the fixed page playoff', (tester) async {
        await _seed(teams: _flat(4), plan: {'qualifiers': 4, 'sections': 1});
        await _pump(tester, size);
        await _generate(tester);
        final codes = (await _knockout(tester)).map((m) => m['matchCode']).toList();
        expect(codes, ['KO1', 'KO2', 'KO3', 'KOF']);
      });

      testWidgets('a plan whose sections do not match the teams is refused, nothing written', (tester) async {
        await _seed(
          teams: [
            for (final s in ['A', 'B'])
              for (var i = 1; i <= 3; i++) ('$s$i', s),
          ],
          plan: {'sections': 1, 'qualifiers': 4},
        );
        await _pump(tester, size);
        await _tap(tester, find.text('Generate Bracket'));
        expect(find.textContaining('Tournament Plan has 1 section but the teams are in 2'), findsOneWidget);
        expect(await _knockout(tester), isEmpty);
      });

      testWidgets('a plan with the knockout switched off is refused', (tester) async {
        await _seed(teams: _flat(6), plan: {'knockout': false, 'qualifiers': 6});
        await _pump(tester, size);
        await _tap(tester, find.text('Generate Bracket'));
        expect(find.textContaining('has no knockout stage'), findsOneWidget);
        expect(await _knockout(tester), isEmpty);
      });

      testWidgets('more than 16 qualifiers is refused', (tester) async {
        await _seed(teams: _flat(18), plan: {'qualifiers': 17, 'sections': 1});
        await _pump(tester, size);
        await _tap(tester, find.text('Generate Bracket'));
        expect(find.textContaining('too many'), findsOneWidget);
        expect(await _knockout(tester), isEmpty);
      });

      testWidgets('cancelling the seed-order question writes nothing', (tester) async {
        await _seed(teams: _flat(6), plan: {'qualifiers': 6, 'sections': 1});
        await _pump(tester, size);
        await _tap(tester, find.text('Generate Bracket'));
        await _tap(tester, find.text('Generate anyway'));
        expect(find.text('Confirm the seed order'), findsOneWidget);
        await _tap(tester, find.text('Cancel'));
        expect(await _knockout(tester), isEmpty);
      });

      testWidgets('badminton is untouched: still has its qualifier picker and Final format', (tester) async {
        await _seed(teams: _flat(4), plan: const {}, sport: 'badminton');
        await _pump(tester, size, sport: 'badminton');
        expect(find.text('Teams qualifying to the knockout stage'), findsOneWidget);
        expect(find.text('Final format'), findsOneWidget);
        expect(find.text('From your Tournament Plan'), findsNothing);
      });
    });
  }
}
