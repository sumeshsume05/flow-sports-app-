import '../../models/admin_access.dart';
import '../sports.dart';

/// Which `/admin/...` pages an account may open. An owner may open all of
/// them; a scorer only the dashboard, the match list of a sport they run, and a
/// single match's setup / scoring pages (the rules decide which matches).
///
/// This only keeps a scorer out of screens whose buttons would fail anyway —
/// `firestore.rules` is the real lock.
bool mayOpenAdminPage(Uri uri, AdminAccess access) {
  if (!access.isAdmin) return false;
  if (access.isOwner) return true;
  final path = uri.path;
  if (path == '/admin' || path == '/admin/') return true;
  if (path == '/admin/matches') {
    return access.canScore(sportFromQuery(uri.queryParameters['sport']));
  }
  final match = RegExp(r'^/admin/matches/[^/]+/(edit|score)$');
  return match.hasMatch(path) && path != '/admin/matches/new/edit';
}
