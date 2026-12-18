import 'package:flutter_test/flutter_test.dart';
import 'package:flow_sports_app/core/utils/admin_route_access.dart';
import 'package:flow_sports_app/models/admin_access.dart';

void main() {
  group('AdminAccess.fromDoc', () {
    test('no doc = not an admin', () {
      final a = AdminAccess.fromDoc(null);
      expect(a.isAdmin, isFalse);
      expect(a.canScore('cricket'), isFalse);
    });

    test('an old admin doc with no role is an owner (nobody is locked out)', () {
      final a = AdminAccess.fromDoc({});
      expect(a.isOwner, isTrue);
      expect(a.canScore('cricket'), isTrue);
      expect(a.canScore('badminton'), isTrue);
    });

    test('role owner', () {
      expect(AdminAccess.fromDoc({'role': 'owner'}).isOwner, isTrue);
    });

    test('scorer may only score the listed sports', () {
      final a = AdminAccess.fromDoc({'role': 'scorer', 'sports': ['cricket']});
      expect(a.isAdmin, isTrue);
      expect(a.isOwner, isFalse);
      expect(a.canScore('cricket'), isTrue);
      expect(a.canScore('badminton'), isFalse);
      expect(a.scoringSports(['badminton', 'cricket']), ['cricket']);
    });

    test('a scorer can be given cricket and badminton together', () {
      final a = AdminAccess.fromDoc({'role': 'scorer', 'sports': ['cricket', 'badminton']});
      expect(a.canScore('cricket'), isTrue);
      expect(a.canScore('badminton'), isTrue);
      expect(a.isOwner, isFalse);
      expect(a.scoringSports(['badminton', 'cricket']), ['badminton', 'cricket']);
    });

    test('scorer with no sports can score nothing', () {
      expect(AdminAccess.fromDoc({'role': 'scorer'}).canScore('cricket'), isFalse);
      expect(AdminAccess.fromDoc({'role': 'scorer', 'sports': 'cricket'}).canScore('cricket'), isFalse);
    });

    test('non-string entries in sports are ignored', () {
      final a = AdminAccess.fromDoc({'role': 'scorer', 'sports': ['cricket', 3, null]});
      expect(a.sports, {'cricket'});
    });

    test('an unknown role gets no powers at all', () {
      final a = AdminAccess.fromDoc({'role': 'superuser', 'sports': ['cricket']});
      expect(a.isOwner, isFalse);
      expect(a.canScore('cricket'), isFalse);
    });
  });

  group('mayOpenAdminPage', () {
    final owner = AdminAccess.owner;
    final scorer = AdminAccess.scorer(['cricket']);

    bool open(String url, AdminAccess a) => mayOpenAdminPage(Uri.parse(url), a);

    test('an owner may open everything', () {
      for (final u in [
        '/admin', '/admin/teams', '/admin/seasons', '/admin/matches/new', '/admin/schedule/generate',
        '/admin/matches/m1/score',
      ]) {
        expect(open(u, owner), isTrue, reason: u);
      }
    });

    test('a non-admin may open nothing', () {
      expect(open('/admin', AdminAccess.none), isFalse);
    });

    test('a scorer gets the dashboard, own-sport match list and a match\'s pages', () {
      expect(open('/admin', scorer), isTrue);
      expect(open('/admin/matches?sport=cricket&category=boys', scorer), isTrue);
      expect(open('/admin/matches/m1/edit?sport=cricket', scorer), isTrue);
      expect(open('/admin/matches/m1/score', scorer), isTrue);
    });

    test('a cricket+badminton scorer gets both sports\' match lists, still no owner pages', () {
      final both = AdminAccess.scorer(['cricket', 'badminton']);
      expect(open('/admin/matches?sport=badminton&category=boys', both), isTrue);
      expect(open('/admin/matches?sport=cricket&category=girls', both), isTrue);
      expect(open('/admin/teams?sport=badminton&category=boys', both), isFalse);
      expect(open('/admin/seasons', both), isFalse);
    });

    test('a scorer cannot open owner pages or another sport\'s list', () {
      for (final u in [
        '/admin/teams?sport=cricket&category=boys',
        '/admin/seasons',
        '/admin/plan?sport=cricket&category=boys',
        '/admin/schedule/generate?sport=cricket&category=boys',
        '/admin/bracket/generate?sport=cricket&category=boys',
        '/admin/matches/new?sport=cricket&category=boys',
        '/admin/matches?sport=badminton&category=boys',
        '/admin/matches',
      ]) {
        expect(open(u, scorer), isFalse, reason: u);
      }
    });
  });
}
