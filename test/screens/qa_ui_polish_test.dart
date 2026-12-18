import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flow_sports_app/models/admin_access.dart';
import 'package:flow_sports_app/screens/admin/admin_dashboard_screen.dart';
import 'package:flow_sports_app/screens/admin/generate_bracket_screen.dart';
import 'package:flow_sports_app/screens/admin/login_screen.dart';
import 'package:flow_sports_app/services/auth_service.dart';
import 'package:flow_sports_app/services/firestore_service.dart';
import 'package:flow_sports_app/state/auth_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

// Three small layout/state issues found while QA-testing the owner and scorer
// roles on a real emulator.

class _RejectingAuth extends Fake implements AuthService {
  @override
  Stream<User?> get authStateChanges => const Stream.empty();

  @override
  Future<UserCredential> signIn({required String email, required String password}) =>
      throw FirebaseAuthException(code: 'invalid-credential', message: 'The supplied credential is incorrect, or has expired.');
}

void main() {
  testWidgets('login: an error line + the keyboard on a small phone does not overflow', (tester) async {
    // 360x640 dp phone with a ~300 dp keyboard open.
    tester.view.physicalSize = const Size(720, 1280);
    tester.view.devicePixelRatio = 2;
    tester.view.viewInsets = const FakeViewPadding(bottom: 600);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ChangeNotifierProvider<AuthState>(
        create: (_) => AuthState(authService: _RejectingAuth()),
        child: const MaterialApp(home: LoginScreen()),
      ),
    );
    await tester.enterText(find.byType(TextField).first, 'a@b.c');
    await tester.enterText(find.byType(TextField).last, 'wrong');
    await tester.ensureVisible(find.text('Sign in'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.textContaining('supplied credential'));
    await tester.pumpAndSettle();

    expect(find.textContaining('supplied credential'), findsOneWidget);
    expect(tester.takeException(), isNull, reason: 'no RenderFlex overflow');
  });

  testWidgets('scorer dashboard: the match-list cards have a gap between them', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: ScorerDashboard(access: AdminAccess.scorer(['cricket']), season: 's1'),
    ));
    await tester.pumpAndSettle();
    final cards = find.byType(Card);
    expect(cards, findsNWidgets(2));
    final gap = tester.getTopLeft(cards.at(1)).dy - tester.getBottomLeft(cards.at(0)).dy;
    expect(gap, greaterThanOrEqualTo(8));
  });

  group('generate bracket: Final format chip reflects an existing bracket', () {
    Future<void> seed(FakeFirebaseFirestore db, {String? finalCode}) async {
      for (var i = 1; i <= 4; i++) {
        await db.collection('teams').doc('t$i').set({
          'sport': 'badminton',
          'category': 'boys',
          'season': '2026',
          'name': 'Team $i',
        });
      }
      if (finalCode != null) {
        await db.collection('matches').doc('f').set({
          'sport': 'badminton',
          'category': 'boys',
          'season': '2026',
          'stage': 'knockout',
          'matchNumber': 9,
          'label': 'Final',
          'matchCode': finalCode,
          'teamA': {'teamId': 't1', 'name': 'Team 1'},
          'teamB': {'teamId': 't2', 'name': 'Team 2'},
          'status': 'upcoming',
        });
      }
    }

    Future<bool> bestOfThreeSelected(WidgetTester tester, FakeFirebaseFirestore db) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: GenerateBracketScreen(
            sport: 'badminton', category: 'boys', season: '2026', service: FirestoreService(firestore: db)),
      ));
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      final button = tester.widget<SegmentedButton<bool>>(find.byType(SegmentedButton<bool>));
      return button.selected.single;
    }

    testWidgets('a Best-of-3 bracket shows Best of 3 selected', (tester) async {
      final db = FakeFirebaseFirestore();
      await seed(db, finalCode: 'KOF1');
      expect(await bestOfThreeSelected(tester, db), isTrue);
    });

    testWidgets('a single-Final bracket shows Single selected', (tester) async {
      final db = FakeFirebaseFirestore();
      await seed(db, finalCode: 'KOF');
      expect(await bestOfThreeSelected(tester, db), isFalse);
    });

    testWidgets('with no bracket yet the default stays Single', (tester) async {
      final db = FakeFirebaseFirestore();
      await seed(db);
      expect(await bestOfThreeSelected(tester, db), isFalse);
    });
  });
}
