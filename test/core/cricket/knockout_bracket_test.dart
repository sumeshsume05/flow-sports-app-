import 'package:flow_sports_app/core/cricket/knockout_bracket.dart';
import 'package:flow_sports_app/core/cricket/tournament_plan.dart';
import 'package:flow_sports_app/core/utils/bracket_resolver.dart';
import 'package:flow_sports_app/core/utils/podium_resolver.dart';
import 'package:flow_sports_app/models/match.dart';
import 'package:flow_sports_app/models/standing_row.dart';
import 'package:flutter_test/flutter_test.dart';

BracketSeed seed(int n, {String? section, int tier = 1}) =>
    BracketSeed(TeamRef(teamId: 't$n', name: 'T$n'), section: section, tier: tier);

List<BracketSeed> flat(int n) => [for (var i = 1; i <= n; i++) seed(i)];

GenericBracket build(List<BracketSeed> seeds, {bool bo3 = false}) => generateKnockoutMatchesGeneric(
    seeds: seeds, sport: 'cricket', category: 'boys', season: '2026', bestOfThreeFinal: bo3);

StandingRow row(String id, int points, {double? nrr, int scored = 0}) {
  final r = StandingRow(teamId: id, teamName: id.toUpperCase());
  r.points = points;
  r.nrr = nrr;
  r.pointsScored = scored;
  return r;
}

/// Plays the whole bracket, always letting the better (lower) seed win, using
/// the real slot-resolution code. Returns every match with its result.
List<Match> playOut(List<Match> matches) {
  var all = [for (var i = 0; i < matches.length; i++) _withId(matches[i], 'm$i')];
  var progressed = true;
  while (progressed) {
    progressed = false;
    for (var i = 0; i < all.length; i++) {
      final m = all[i];
      if (m.result != null || m.teamA.isTbd || m.teamB.isTbd) continue;
      final a = int.parse(m.teamA.teamId!.substring(1));
      final b = int.parse(m.teamB.teamId!.substring(1));
      final done = _withResult(m, a < b ? MatchResult.teamA : MatchResult.teamB);
      final updates = resolveDependentSlots(
          completed: done, otherKnockoutMatches: [for (final o in all) if (o.id != m.id) o]);
      all = [
        for (final o in all)
          if (o.id == m.id) done else updates.firstWhere((u) => u.id == o.id, orElse: () => o),
      ];
      progressed = true;
    }
  }
  return all;
}

Match _withId(Match m, String id) => Match(
    id: id,
    sport: m.sport,
    category: m.category,
    season: m.season,
    stage: m.stage,
    matchNumber: m.matchNumber,
    label: m.label,
    matchCode: m.matchCode,
    teamA: m.teamA,
    teamB: m.teamB,
    teamASource: m.teamASource,
    teamBSource: m.teamBSource,
    status: m.status,
    notifyTopic: m.notifyTopic);

Match _withResult(Match m, MatchResult r) => Match(
    id: m.id,
    sport: m.sport,
    category: m.category,
    season: m.season,
    stage: m.stage,
    matchNumber: m.matchNumber,
    label: m.label,
    matchCode: m.matchCode,
    teamA: m.teamA,
    teamB: m.teamB,
    teamASource: m.teamASource,
    teamBSource: m.teamBSource,
    scoreA: 1,
    scoreB: 0,
    result: r,
    status: MatchStatus.completed,
    notifyTopic: m.notifyTopic);

void main() {
  group('bracket order', () {
    test('standard seeding: 1 and 2 can only meet in the Final', () {
      expect(bracketOrder(2), [1, 2]);
      expect(bracketOrder(4), [1, 4, 2, 3]);
      expect(bracketOrder(8), [1, 8, 4, 5, 2, 7, 3, 6]);
      expect(bracketOrder(16).take(4), [1, 16, 8, 9]);
    });
  });

  group('shapes', () {
    test('6 teams: seeds 1 and 2 get a bye; 3v6 and 4v5 play the Quarterfinals', () {
      final b = build(flat(6));
      final qf = b.matches.where((m) => m.matchCode.startsWith('QF')).toList();
      expect(qf.length, 2);
      final pairs = {for (final m in qf) {m.teamA.name, m.teamB.name}};
      expect(pairs, {
        {'T3', 'T6'},
        {'T4', 'T5'}
      });
      expect(b.byes.map((t) => t.name), ['T1', 'T2']);
      expect(b.matches.where((m) => m.matchCode.startsWith('SF')).length, 2);
      expect(b.matches.where((m) => m.matchCode == 'KOF').length, 1);
      expect(b.matches.length, 5); // n - 1
      // The bye teams are already named in the Semifinals, from their seed.
      final sf = b.matches.where((m) => m.matchCode.startsWith('SF')).toList();
      expect(sf.expand((m) => [m.teamA.name, m.teamB.name]).whereType<String>().toSet(), {'T1', 'T2'});
    });

    test('5 teams: seeds 1, 2, 3 get byes; only 4 v 5 plays first', () {
      final b = build(flat(5));
      final qf = b.matches.where((m) => m.matchCode.startsWith('QF')).toList();
      expect(qf.length, 1);
      expect({qf.single.teamA.name, qf.single.teamB.name}, {'T4', 'T5'});
      expect(qf.single.label, 'Quarterfinal');
      expect(b.byes.map((t) => t.name), ['T1', 'T2', 'T3']);
      expect(b.matches.length, 4);
    });

    test('7 teams: only seed 1 gets a bye', () {
      final b = build(flat(7));
      expect(b.byes.map((t) => t.name), ['T1']);
      expect(b.matches.where((m) => m.matchCode.startsWith('QF')).length, 3);
    });

    test('8 teams: 1v8, 4v5 in one half and 2v7, 3v6 in the other; nobody has a bye', () {
      final b = build(flat(8));
      final qf = b.matches.where((m) => m.matchCode.startsWith('QF')).toList();
      expect(qf.map((m) => '${m.teamA.name}${m.teamB.name}'), ['T1T8', 'T4T5', 'T2T7', 'T3T6']);
      expect(b.byes, isEmpty);
      expect(b.matches.length, 7);
    });

    test('9 teams adds a Round of 16 with one match; 16 teams has eight', () {
      final nine = build(flat(9));
      final r16 = nine.matches.where((m) => m.matchCode.startsWith('R16_')).toList();
      expect(r16.length, 1);
      expect({r16.single.teamA.name, r16.single.teamB.name}, {'T8', 'T9'});
      expect(r16.single.label, 'Round of 16 — Match 1');
      expect(nine.byes.length, 7);
      final sixteen = build(flat(16));
      expect(sixteen.matches.where((m) => m.matchCode.startsWith('R16_')).length, 8);
      expect(sixteen.matches.length, 15);
    });

    test('every team count from 5 to 16 builds n-1 matches, numbered 1..n-1, with unique codes', () {
      for (var n = 5; n <= 16; n++) {
        final b = build(flat(n));
        expect(b.matches.length, n - 1, reason: '$n teams');
        expect(b.matches.map((m) => m.matchNumber).toList(), [for (var i = 1; i < n; i++) i]);
        expect(b.matches.map((m) => m.matchCode).toSet().length, n - 1);
        expect(b.matches.last.matchCode, 'KOF');
      }
    });

    test('best-of-3 Final gives KOF1 and KOF2 sharing the same sources', () {
      final b = build(flat(6), bo3: true);
      final f1 = b.matches.firstWhere((m) => m.matchCode == 'KOF1');
      final f2 = b.matches.firstWhere((m) => m.matchCode == 'KOF2');
      expect(f1.teamASource?.matchCode, f2.teamASource?.matchCode);
      expect(f1.teamBSource?.matchCode, f2.teamBSource?.matchCode);
      expect(b.matches.length, 6);
    });
  });

  group('playing it out', () {
    test('slots resolve through every round and the best seed wins, for 5..16 teams', () {
      for (var n = 5; n <= 16; n++) {
        final played = playOut(build(flat(n)).matches);
        expect(played.every((m) => m.result != null), isTrue, reason: '$n teams: all played');
        final fin = played.firstWhere((m) => m.matchCode == 'KOF');
        expect(fin.teamA.name, 'T1', reason: '$n teams');
        expect(fin.teamB.name, 'T2', reason: '$n teams');
      }
    });

    test('podium: champion, runner-up and both Semifinal losers', () {
      final played = playOut(build(flat(6)).matches);
      final p = computePodium(played)!;
      expect(p.champion.name, 'T1');
      expect(p.runnerUp.name, 'T2');
      // SF1 = T1 v winner of (T4 v T5) = T4; SF2 = T2 v winner of (T3 v T6) = T3.
      expect(p.semifinalists.map((t) => t.name).toSet(), {'T4', 'T3'});
    });

    test('podium is undecided until the Semifinals are played', () {
      final all = build(flat(6)).matches;
      expect(computePodium(all), isNull);
    });
  });

  group('same-section teams are kept apart in the first round', () {
    test('8 teams, 2 sections of 4: no first-round match is a same-section match', () {
      // Seeds: A winner, B winner, then runner-ups, 3rd place, ...
      // As the standard bracket would pair them, 4v5 (A v A) and 3v6 (B v B)
      // are same-section matches; swapping the two runners-up fixes both.
      final seeds = [
        seed(1, section: 'A', tier: 1),
        seed(2, section: 'B', tier: 1),
        seed(3, section: 'B', tier: 2),
        seed(4, section: 'A', tier: 2),
        seed(5, section: 'A', tier: 3),
        seed(6, section: 'B', tier: 3),
        seed(7, section: 'A', tier: 4),
        seed(8, section: 'B', tier: 4),
      ];
      final b = build(seeds);
      expect(b.sameSectionMatches, 0);
      final qf = b.matches.where((m) => m.matchCode.startsWith('QF'));
      for (final m in qf) {
        final secA = seeds.firstWhere((s) => s.team.teamId == m.teamA.teamId).section;
        final secB = seeds.firstWhere((s) => s.team.teamId == m.teamB.teamId).section;
        expect(secA, isNot(secB), reason: '${m.teamA.name} v ${m.teamB.name}');
      }
    });

    test('seeds 1 and 2 never move, and every team still plays exactly once in round 1', () {
      final seeds = [
        for (var i = 1; i <= 8; i++) seed(i, section: i.isOdd ? 'A' : 'B', tier: (i + 1) ~/ 2),
      ];
      final b = build(seeds);
      final qf = b.matches.where((m) => m.matchCode.startsWith('QF')).toList();
      final names = qf.expand((m) => [m.teamA.name, m.teamB.name]).toList();
      expect(names.toSet().length, 8);
      final top = qf.first;
      expect(top.teamA.name, 'T1');
      expect(qf.any((m) => m.teamA.name == 'T2' || m.teamB.name == 'T2'), isTrue);
    });

    test('an unavoidable same-section match is counted so the screen can warn', () {
      // Everybody is in section A: nothing can be separated.
      final b = build([for (var i = 1; i <= 6; i++) seed(i, section: 'A')]);
      expect(b.sameSectionMatches, 2);
    });

    test('byes are never moved to separate sections', () {
      final seeds = [
        seed(1, section: 'A', tier: 1),
        seed(2, section: 'B', tier: 1),
        seed(3, section: 'A', tier: 2),
        seed(4, section: 'A', tier: 2),
        seed(5, section: 'B', tier: 3),
        seed(6, section: 'B', tier: 3),
      ];
      final b = build(seeds);
      expect(b.byes.map((t) => t.name), ['T1', 'T2']);
    });
  });

  group('seeding', () {
    test('section winners first, then runners-up, best record first inside each', () {
      final s = seedSectionQualifiers(
        sections: ['A', 'B', 'C'],
        direct: [
          [row('a1', 6, nrr: 0.5), row('a2', 4)],
          [row('b1', 8), row('b2', 2)],
          [row('c1', 6, nrr: 1.5), row('c2', 4)],
        ],
        runnersUp: [null, null, null],
        wildcards: 0,
      );
      expect(s.seeds.map((e) => e.teamId), ['b1', 'c1', 'a1', 'a2', 'c2', 'b2']);
    });

    test('net run rate breaks a points tie between sections', () {
      final s = seedSectionQualifiers(
        sections: ['A', 'B'],
        direct: [
          [row('a1', 6, nrr: 0.5)],
          [row('b1', 6, nrr: 1.2)],
        ],
        runnersUp: [null, null],
        wildcards: 0,
      );
      expect(s.seeds.map((e) => e.teamId), ['b1', 'a1']);
    });

    test('wildcards are the best runners-up and come last; the rest are left out', () {
      final s = seedSectionQualifiers(
        sections: ['A', 'B', 'C'],
        direct: [
          [row('a1', 6)],
          [row('b1', 6)],
          [row('c1', 6)],
        ],
        runnersUp: [row('a2', 4, nrr: 0.1), row('b2', 2), row('c2', 4, nrr: 0.9)],
        wildcards: 2,
      );
      expect(s.seeds.map((e) => e.teamId), ['a1', 'b1', 'c1', 'c2', 'a2']);
      expect(s.seeds.where((e) => e.wildcard).length, 2);
      expect(s.out.map((e) => e.teamId), ['b2']);
    });

    test('with no wildcards in the plan, the runners-up are out, not "candidates"', () {
      final s = seedSectionQualifiers(
        sections: ['A', 'B'],
        direct: [
          [row('a1', 6)],
          [row('b1', 4)],
        ],
        runnersUp: [row('a2', 2), row('b2', 2)],
        wildcards: 0,
      );
      expect(s.seeds.map((e) => e.teamId), ['a1', 'b1']);
      expect(s.out, isEmpty);
    });

    test('level teams in the same tier must be confirmed — including at the wildcard cut-off', () {
      final s = seedSectionQualifiers(
        sections: ['A', 'B', 'C'],
        direct: [
          [row('a1', 6, nrr: 1)],
          [row('b1', 4, nrr: 1)],
          [row('c1', 2, nrr: 1)],
        ],
        runnersUp: [row('a2', 3, nrr: 0.2), row('b2', 3, nrr: 0.2), row('c2', 1)],
        wildcards: 1,
      );
      final ordered = [...s.seeds, ...s.out];
      final groups = levelSeedGroups(ordered, s.seeds.length);
      expect(groups.length, 1);
      expect(groups.single.map((e) => e.teamId), ['a2', 'b2']);
    });

    test('different tiers are never "level" even with equal records', () {
      final s = seedSectionQualifiers(
        sections: ['A', 'B'],
        direct: [
          [row('a1', 4, nrr: 1), row('a2', 4, nrr: 1)],
          [row('b1', 2), row('b2', 0)],
        ],
        runnersUp: [null, null],
        wildcards: 0,
      );
      expect(levelSeedGroups(s.seeds, s.seeds.length), isEmpty);
    });

    test('teams level only below the cut-off do not need confirming', () {
      final s = seedSectionQualifiers(
        sections: ['A', 'B', 'C'],
        direct: [
          [row('a1', 6)],
          [row('b1', 5)],
          [row('c1', 4)],
        ],
        runnersUp: [row('a2', 3), row('b2', 2), row('c2', 2)],
        wildcards: 1,
      );
      expect(levelSeedGroups([...s.seeds, ...s.out], s.seeds.length), isEmpty);
    });

    test('no run rate: total score is used, as for badminton rows', () {
      expect(compareRecords(row('x', 4, scored: 50), row('y', 4, scored: 40)), lessThan(0));
      expect(levelRecords(row('x', 4, scored: 50), row('y', 4, scored: 50)), isTrue);
    });
  });

  group('plan limits', () {
    test('16 is the largest knockout; 6 teams show the byes warning in the preview', () {
      expect(knockoutSupported(16), isTrue);
      final p = previewTournament(
          teamCount: 6,
          sectionSizes: const [],
          config: const CricketTournamentConfig(qualifiers: 6),
          defaultOvers: 6);
      expect(p.canGenerate, isTrue);
      expect(p.warnings.any((w) => w.contains('top 2 seeds get a bye')), isTrue);
      expect(p.overs.keys, contains(CricketStage.quarterfinal));
    });

    test('one bye reads in the singular', () {
      final p = previewTournament(
          teamCount: 7,
          sectionSizes: const [],
          config: const CricketTournamentConfig(qualifiers: 7),
          defaultOvers: 6);
      expect(p.warnings.any((w) => w.contains('the top seed gets a bye (skips the first round)')), isTrue);
    });
  });
}
