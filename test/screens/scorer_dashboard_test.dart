import 'package:flow_sports_app/models/admin_access.dart';
import 'package:flow_sports_app/screens/admin/admin_dashboard_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

// What a scorer account sees on its dashboard: only the sports it may run,
// none of the owner's seasons / teams / schedule / reset controls.

Future<List<String>> _pump(WidgetTester tester, AdminAccess access, {String? season = 's1'}) async {
  final pushed = <String>[];
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (c, s) => ScorerDashboard(access: access, season: season)),
      GoRoute(
        path: '/admin/matches',
        builder: (c, s) {
          pushed.add(s.uri.toString());
          return const Scaffold(body: Text('match list'));
        },
      ),
    ],
  );
  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  await tester.pumpAndSettle();
  return pushed;
}

void main() {
  testWidgets('a cricket scorer sees only the cricket boys and girls match lists', (tester) async {
    await _pump(tester, AdminAccess.scorer(['cricket']));
    expect(find.text('Scoring'), findsOneWidget);
    expect(find.textContaining('Cricket'), findsNWidgets(2));
    expect(find.textContaining('Badminton'), findsNothing);
    for (final owner in ['Seasons', 'Teams', 'Generate Schedule', 'Test Lab', 'Seed Initial Data']) {
      expect(find.text(owner), findsNothing, reason: owner);
    }
  });

  testWidgets('a cricket + badminton scorer sees both sports\' lists', (tester) async {
    await _pump(tester, AdminAccess.scorer(['cricket', 'badminton']));
    expect(find.textContaining('Cricket'), findsNWidgets(2));
    expect(find.textContaining('Badminton'), findsNWidgets(2));
    expect(find.text('Seasons'), findsNothing);
  });

  testWidgets('tapping a list opens that sport and category\'s matches', (tester) async {
    final pushed = await _pump(tester, AdminAccess.scorer(['cricket']));
    await tester.tap(find.textContaining('Cricket').first);
    await tester.pumpAndSettle();
    expect(pushed.single, startsWith('/admin/matches?sport=cricket&category='));
  });

  testWidgets('a scorer with no sport gets a clear note, not an empty page', (tester) async {
    await _pump(tester, AdminAccess.scorer([]));
    expect(find.textContaining('no sport assigned'), findsOneWidget);
  });

  testWidgets('with no active season the scorer is told to ask the owner', (tester) async {
    await _pump(tester, AdminAccess.scorer(['cricket']), season: null);
    expect(find.textContaining('No season is active'), findsOneWidget);
  });
}
