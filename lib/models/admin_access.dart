/// What a signed-in admin account may do, read from its `admins/{uid}` doc.
///
/// - No `role` field (every admin created before roles existed) = **owner**,
///   so existing logins keep working untouched.
/// - `role: 'owner'` — everything.
/// - `role: 'scorer'` + `sports: ['cricket']` — may only run the matches of
///   those sports (scores, toss, squads, results, commentary). No teams,
///   seasons, schedule/bracket generation, resets or settings.
/// - Any other role value gets no powers at all (least privilege), and the
///   Firestore rules treat it the same way.
///
/// The rules in `firestore.rules` are what actually enforce this; the app only
/// hides what an account could not do anyway.
enum AdminRole { owner, scorer }

class AdminAccess {
  /// Null = not an admin at all.
  final AdminRole? role;

  /// The sports a scorer may run (ignored for an owner, who may run all).
  final Set<String> sports;

  /// True for a role value this app does not know: signed in, but no powers.
  final bool unknownRole;

  const AdminAccess._(this.role, this.sports, {this.unknownRole = false});

  static const none = AdminAccess._(null, {});
  static const owner = AdminAccess._(AdminRole.owner, {});

  factory AdminAccess.scorer(Iterable<String> sports) => AdminAccess._(AdminRole.scorer, sports.toSet());

  /// [data] is the admin doc's fields, or null when the doc does not exist.
  factory AdminAccess.fromDoc(Map<String, dynamic>? data) {
    if (data == null) return none;
    final role = data['role'];
    if (role == null || role == 'owner') return owner;
    if (role == 'scorer') {
      final raw = data['sports'];
      return AdminAccess.scorer([if (raw is List) ...raw.whereType<String>()]);
    }
    return const AdminAccess._(AdminRole.scorer, {}, unknownRole: true);
  }

  bool get isAdmin => role != null;
  bool get isOwner => role == AdminRole.owner;
  bool get isScorer => role == AdminRole.scorer;

  /// May this account run (score / edit) the matches of [sport]?
  bool canScore(String sport) => isOwner || (isScorer && sports.contains(sport));

  /// The sports this account may run, out of [all].
  List<String> scoringSports(Iterable<String> all) => [for (final s in all) if (canScore(s)) s];
}
