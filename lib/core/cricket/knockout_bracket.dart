import '../../models/match.dart';
import '../../models/standing_row.dart';
import '../utils/bracket_resolver.dart';
import 'tournament_plan.dart';

// ---- seeding ----------------------------------------------------------------

/// One qualifying team with where it came from. [tier] is how it placed in its
/// own section (1 = section winner, 2 = runner-up, …); wildcards and a flat
/// league's single table share one tier each.
class SeedEntry {
  final StandingRow row;
  final String? section;
  final int tier;
  final bool wildcard;

  const SeedEntry(
    this.row, {
    this.section,
    required this.tier,
    this.wildcard = false,
  });

  String get teamId => row.teamId;
  String get teamName => row.teamName;
}

/// Tier number given to wildcards, after every section placing.
const wildcardTier = 1000;

/// Best first: points, then net run rate (or total score when there is no
/// run rate), then total score. Dead-level teams compare equal.
int compareRecords(StandingRow a, StandingRow b) {
  if (a.points != b.points) return b.points.compareTo(a.points);
  final an = a.nrr, bn = b.nrr;
  if (an != null && bn != null) {
    if ((an - bn).abs() > 1e-9) return bn.compareTo(an);
  } else if (a.pointsScored != b.pointsScored) {
    return b.pointsScored.compareTo(a.pointsScored);
  }
  return 0;
}

bool levelRecords(StandingRow a, StandingRow b) => compareRecords(a, b) == 0;

List<T> _sortedBy<T>(List<T> items, int Function(T, T) compare) {
  final indexed = [for (var i = 0; i < items.length; i++) (i, items[i])];
  indexed.sort((x, y) {
    final c = compare(x.$2, y.$2);
    return c != 0 ? c : x.$1.compareTo(y.$1);
  });
  return [for (final e in indexed) e.$2];
}

/// The qualifiers in seed order plus the wildcard candidates left out.
class Seeding {
  final List<SeedEntry> seeds;

  /// Wildcard candidates that did not make it, best first.
  final List<SeedEntry> out;

  const Seeding(this.seeds, this.out);
}

/// Orders the qualifiers of a sectioned league: every section's winner first
/// (best record first), then every runner-up, and so on, then the wildcards.
/// [direct] holds each section's qualifying teams in that section's own order
/// (best first); [runnersUp] has each section's best team *outside* its direct
/// places (null if none) — the wildcard candidates.
Seeding seedSectionQualifiers({
  required List<String> sections,
  required List<List<StandingRow>> direct,
  required List<StandingRow?> runnersUp,
  required int wildcards,
}) {
  assert(
    sections.length == direct.length && sections.length == runnersUp.length,
  );
  final seeds = <SeedEntry>[];
  final deepest = direct.fold<int>(0, (m, l) => l.length > m ? l.length : m);
  for (var tier = 1; tier <= deepest; tier++) {
    final entries = [
      for (var s = 0; s < sections.length; s++)
        if (direct[s].length >= tier)
          SeedEntry(direct[s][tier - 1], section: sections[s], tier: tier),
    ];
    seeds.addAll(_sortedBy(entries, (a, b) => compareRecords(a.row, b.row)));
  }
  final pool = _sortedBy([
    for (var s = 0; s < sections.length; s++)
      if (runnersUp[s] != null)
        SeedEntry(
          runnersUp[s]!,
          section: sections[s],
          tier: wildcardTier,
          wildcard: true,
        ),
  ], (a, b) => compareRecords(a.row, b.row));
  final take = wildcards.clamp(0, pool.length);
  // With no wildcards in the plan, the runners-up are simply out — not "candidates".
  return Seeding([
    ...seeds,
    ...pool.take(take),
  ], wildcards > 0 ? pool.skip(take).toList() : const []);
}

/// Runs of teams that are dead level *and* in the same tier, where at least
/// one of them is a qualifier — the admin must confirm their order, because it
/// decides who plays whom, who gets a bye, or who is the last wildcard in.
/// [ordered] is the seeds followed by the wildcard candidates left out.
List<List<SeedEntry>> levelSeedGroups(List<SeedEntry> ordered, int qualified) {
  final out = <List<SeedEntry>>[];
  var i = 0;
  while (i < ordered.length) {
    var j = i;
    while (j + 1 < ordered.length &&
        ordered[j + 1].tier == ordered[i].tier &&
        levelRecords(ordered[j + 1].row, ordered[i].row)) {
      j++;
    }
    if (j > i && i < qualified) out.add(ordered.sublist(i, j + 1));
    i = j + 1;
  }
  return out;
}

// ---- the bracket ---------------------------------------------------------------

/// A seeded team as the bracket sees it.
class BracketSeed {
  final TeamRef team;
  final String? section;
  final int tier;

  const BracketSeed(this.team, {this.section, this.tier = 1});
}

class GenericBracket {
  final List<Match> matches;

  /// First-round matches that still pit two teams of the same section against
  /// each other (0 when none, or when there are no sections).
  final int sameSectionMatches;

  /// Teams that skip the first round, in seed order.
  final List<TeamRef> byes;

  const GenericBracket(this.matches, this.sameSectionMatches, this.byes);
}

/// Standard seed order of the bracket slots: for 8, [1,8,4,5,3,6,2,7] — slots
/// 2k and 2k+1 meet, and seeds 1 and 2 can only meet in the Final.
List<int> bracketOrder(int size) {
  var order = [1, 2];
  while (order.length < size) {
    final next = order.length * 2;
    order = [
      for (final s in order) ...[s, next + 1 - s],
    ];
  }
  return order;
}

int _clashes(List<BracketSeed?> slots) {
  var n = 0;
  for (var i = 0; i + 1 < slots.length; i += 2) {
    final a = slots[i], b = slots[i + 1];
    if (a != null && b != null && a.section != null && a.section == b.section) {
      n++;
    }
  }
  return n;
}

/// Moves teams of the same tier between first-round matches to separate
/// same-section opponents. Seeds 1 and 2 never move (so they stay in opposite
/// halves), and nobody gains or loses a bye. Greedy, and only keeps a swap that
/// strictly reduces the number of same-section matches.
void _separateSections(List<BracketSeed?> slots, List<int> seedAt) {
  var best = _clashes(slots);
  var improved = true;
  while (best > 0 && improved) {
    improved = false;
    for (var p = 0; p + 1 < slots.length && best > 0; p += 2) {
      final a = slots[p], b = slots[p + 1];
      if (a == null ||
          b == null ||
          a.section == null ||
          a.section != b.section) {
        continue;
      }
      // Try moving either team of the clashing match.
      for (final mover in [p + 1, p]) {
        if (seedAt[mover] <= 2) continue;
        final moving = slots[mover]!;
        for (var q = 0; q < slots.length; q++) {
          if (q ~/ 2 == mover ~/ 2 || seedAt[q] <= 2) continue;
          final other = slots[q];
          final partner = slots[q ^ 1];
          if (other == null || partner == null || other.tier != moving.tier) {
            continue;
          }
          slots[mover] = other;
          slots[q] = moving;
          final now = _clashes(slots);
          if (now < best) {
            best = now;
            improved = true;
            break;
          }
          slots[mover] = moving;
          slots[q] = other;
        }
        if (improved) break;
      }
      if (improved) break;
    }
  }
}

class _Node {
  final TeamRef? team;
  final int? seed;
  final String? code;
  const _Node.team(this.team, this.seed) : code = null;
  const _Node.winner(this.code) : team = null, seed = null;
}

/// Builds a single-elimination knockout for 5 to 16 [seeds] (best first). Seeds
/// beyond the last team are byes, so the top seeds skip the first round: 6
/// teams give seeds 1 and 2 a bye. Match codes are `R16_n`, `QF n`, `SF n` and
/// the Final (`KOF`, or `KOF1`/`KOF2` for a best-of-3 Final), all resolved by
/// the existing winner/loser source logic. Same-section teams are kept apart in
/// the first round where possible (see [GenericBracket.sameSectionMatches]).
GenericBracket generateKnockoutMatchesGeneric({
  required List<BracketSeed> seeds,
  required String sport,
  required String category,
  required String season,
  bool bestOfThreeFinal = false,
}) {
  final n = seeds.length;
  assert(
    n >= 3 && n <= maxKnockoutTeams,
    'a generic knockout needs 3 to 16 teams',
  );
  final size = knockoutBracketSize(n);
  final order = bracketOrder(size);

  final slots = <BracketSeed?>[
    for (final s in order) s <= n ? seeds[s - 1] : null,
  ];
  _separateSections(slots, order);
  final seedOf = {for (var i = 0; i < n; i++) seeds[i].team.teamId: i + 1};

  var nodes = <_Node?>[
    for (final s in slots)
      s == null ? null : _Node.team(s.team, seedOf[s.team.teamId]),
  ];

  final matches = <Match>[];
  var number = 1;
  var teamsLeft = size;
  while (teamsLeft > 2) {
    final prefix = switch (teamsLeft) {
      16 => 'R16_',
      8 => 'QF',
      _ => 'SF',
    };
    final realPairs = [
      for (var i = 0; i < nodes.length; i += 2)
        if (nodes[i] != null && nodes[i + 1] != null) i,
    ].length;
    final next = <_Node?>[];
    var index = 0;
    for (var i = 0; i < nodes.length; i += 2) {
      final a = nodes[i], b = nodes[i + 1];
      if (a == null || b == null) {
        next.add(a ?? b);
        continue;
      }
      index++;
      final code = '$prefix$index';
      final name = switch (teamsLeft) {
        16 => 'Round of 16',
        8 => 'Quarterfinal',
        _ => 'Semifinal',
      };
      final label = teamsLeft == 16
          ? 'Round of 16 — Match $index'
          : (realPairs == 1 ? name : '$name $index');
      matches.add(
        _match(
          sport: sport,
          category: category,
          season: season,
          number: number++,
          label: label,
          code: code,
          a: a,
          b: b,
        ),
      );
      next.add(_Node.winner(code));
    }
    nodes = next;
    teamsLeft ~/= 2;
  }

  final a = nodes[0]!, b = nodes[1]!;
  matches.addAll(
    buildFinalGames(
      teamA: a.team ?? TeamRef.tbd,
      teamB: b.team ?? TeamRef.tbd,
      teamASource: a.team != null
          ? MatchSource.seed(a.seed)
          : MatchSource.winnerOf(a.code),
      teamBSource: b.team != null
          ? MatchSource.seed(b.seed)
          : MatchSource.winnerOf(b.code),
      sport: sport,
      category: category,
      season: season,
      startMatchNumber: number,
      bestOfThreeFinal: bestOfThreeFinal,
    ),
  );

  final byes = [
    for (var s = 1; s <= n && s <= size - n; s++) seeds[s - 1].team,
  ];
  return GenericBracket(matches, _clashes(slots), byes);
}

Match _match({
  required String sport,
  required String category,
  required String season,
  required int number,
  required String label,
  required String code,
  required _Node a,
  required _Node b,
}) {
  MatchSource source(_Node n) =>
      n.team != null ? MatchSource.seed(n.seed) : MatchSource.winnerOf(n.code);
  return Match(
    id: '',
    sport: sport,
    category: category,
    season: season,
    stage: MatchStage.knockout,
    matchNumber: number,
    label: label,
    matchCode: code,
    teamA: a.team ?? TeamRef.tbd,
    teamB: b.team ?? TeamRef.tbd,
    teamASource: source(a),
    teamBSource: source(b),
    status: MatchStatus.upcoming,
    notifyTopic: '${sport}_$category',
  );
}
