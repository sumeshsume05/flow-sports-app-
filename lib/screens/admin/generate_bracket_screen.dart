import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/constants.dart';
import '../../core/cricket/knockout_bracket.dart';
import '../../core/cricket/knockout_series.dart';
import '../../core/cricket/tournament_plan.dart';
import '../../core/design/app_colors.dart';
import '../../core/design/app_radius.dart';
import '../../core/design/app_spacing.dart';
import '../../core/utils/bracket_resolver.dart';
import '../../core/utils/round_robin.dart';
import '../../core/utils/sections.dart';
import '../../core/utils/sport_standings.dart';
import '../../core/utils/standings_calculator.dart';
import '../../models/match.dart';
import '../../models/standing_row.dart';
import '../../models/team.dart';
import '../../services/firestore_service.dart';
import '../../widgets/online_guard.dart';

/// One qualification group feeding the knockout bracket: either the whole
/// category (non-sectioned — [label] is null, [qualifyCount] is whatever
/// the admin picked: 2, 3, or 4 — see [_GenerateBracketScreenState._flatQualifyCount]),
/// or one league section (sectioned — [label] is the section name, e.g.
/// 'A', [qualifyCount] fixed at 2). Mutable so the admin's manual reorder
/// (move up/down) can update it in place with setState, without a full
/// reload.
class _SectionPanel {
  final String? label;
  final String? section;
  final int qualifyCount;
  List<StandingRow> candidates;
  final TieChainResult? chain;

  /// How many of this panel's league matches have a final result.
  final LeagueProgress progress;

  /// Runs of dead-level teams inside the qualifying places whose order decides
  /// who plays whom — the admin must confirm their order before generating.
  final List<List<StandingRow>> seedTies;

  /// The section's whole table, best first — the wildcard candidates are
  /// whoever is left after the direct qualifiers.
  final List<StandingRow> standings;

  _SectionPanel({
    required this.label,
    required this.section,
    required this.qualifyCount,
    required this.candidates,
    required this.chain,
    required this.progress,
    required this.seedTies,
    this.standings = const [],
  });
}

class GenerateBracketScreen extends StatefulWidget {
  final String sport;
  final String category;
  final String season;

  /// Injectable for tests; the real app uses the live Firestore.
  final FirestoreService? service;

  const GenerateBracketScreen(
      {super.key, required this.sport, required this.category, required this.season, this.service});

  @override
  State<GenerateBracketScreen> createState() => _GenerateBracketScreenState();
}

class _GenerateBracketScreenState extends State<GenerateBracketScreen> {
  late final _firestoreService = widget.service ?? FirestoreService();
  List<_SectionPanel>? _panels;
  final Set<int> _schedulingIndexes = {};
  bool _generating = false;
  String? _message;

  /// Qualifier count for the non-sectioned (flat league table) case only —
  /// admin-chosen (2, 3, or 4), defaulting to 4 so nothing changes unless
  /// they pick differently. Irrelevant once a category is sectioned (that
  /// case stays fixed at 2 sections x 2 qualifiers each).
  int _flatQualifyCount = 4;

  /// Final format — orthogonal to qualifier count/sectioning, applies either
  /// way. Admin-chosen at generation time; baked into which Final matches
  /// get created (see bracket_resolver.dart's _finalGames).
  bool _bestOfThreeFinal = false;

  /// Cricket only: the admin's Tournament Plan, which decides the qualifier
  /// count, wildcards and Final format (the pickers below are badminton's).
  CricketTournamentConfig? _plan;

  /// Cricket only: the admin's own order of the combined seed list (team ids),
  /// or null to use the computed one. Cleared whenever the tables change.
  List<String>? _seedOverride;

  bool get _planDriven => widget.sport == Sport.cricket;

  int get _wildcards => _planDriven && _panels != null && _panels!.length > 1 ? (_plan?.wildcards ?? 0) : 0;

  /// Whether this plan seeds teams across sections (or a flat league of 5+)
  /// with the new generator, instead of one of the fixed shapes: the fixed 2,
  /// 3 and 4 team shapes and 2 sections x 2 qualifiers stay exactly as they were.
  static bool _combinedSeeding({
    required bool planDriven,
    required int sections,
    required int qualifiers,
    required int wildcards,
  }) {
    if (!planDriven) return false;
    if (sections > 1) return !(sections == 2 && qualifiers == 2 && wildcards == 0);
    return qualifiers >= 5;
  }

  /// Existing knockout matches for this category/season, refreshed on every
  /// [_load] — used only to detect whether a best-of-3 Final has split 1-1
  /// and needs its decider (Game 3) scheduled (see [_needsFinalGame3]).
  /// Unrelated to [_panels], which drive bracket *generation*, not matches
  /// that already exist.
  List<Match> _knockoutMatches = [];
  bool _schedulingGame3 = false;

  static bool _hasCode(List<Match> matches, String code) => matches.any((m) => m.matchCode == code);

  Match? _byCode(String code) {
    for (final m in _knockoutMatches) {
      if (m.matchCode == code) return m;
    }
    return null;
  }

  bool get _needsFinalGame3 {
    final kof1 = _byCode('KOF1');
    final kof2 = _byCode('KOF2');
    if (kof1 == null || kof2 == null || _byCode('KOF3') != null) return false;
    bool decided(Match m) => m.hasFinalResult && m.result != MatchResult.tie;
    if (!decided(kof1) || !decided(kof2)) return false;
    final aWins = [kof1, kof2].where((m) => m.result == MatchResult.teamA).length;
    final bWins = [kof1, kof2].where((m) => m.result == MatchResult.teamB).length;
    return aWins == 1 && bWins == 1;
  }

  _SectionPanel _buildPanel({
    required String? label,
    required String? section,
    required int qualifyCount,
    required List<Team> teams,
    required List<Match> leagueMatches,
    required List<Match> tiebreakerMatches,
    bool combined = false,
  }) {
    final standings =
        computeSportStandings(sport: widget.sport, teams: teams, leagueMatches: leagueMatches);
    final rawCandidates = candidatesForTopFour(standings, cutoffCount: qualifyCount);
    final cluster = decidingTieCluster(rawCandidates, cutoffCount: qualifyCount);

    TieChainResult? chain;
    var candidates = rawCandidates;
    var clusterStart = 0;
    if (cluster != null) {
      clusterStart = rawCandidates.indexWhere((r) => r.teamId == cluster.first.teamId);
      // The cut-off lets the chain stop as soon as a still-level group can no
      // longer change who qualifies (no pointless extra rounds).
      chain = resolveTieChain(
        originalCluster: cluster,
        allTiebreakerMatches: tiebreakerMatches,
        cutoffCount: qualifyCount,
        clusterStartIndex: clusterStart,
      );
      candidates = List.of(rawCandidates);
      for (var k = 0; k < chain.order.length; k++) {
        candidates[clusterStart + k] = chain.order[k];
      }
    }
    final runs = levelRuns(candidates, chain: chain, clusterStart: clusterStart);
    return _SectionPanel(
      label: label,
      section: section,
      qualifyCount: qualifyCount,
      candidates: candidates,
      chain: chain,
      progress: leagueProgress(leagueMatches),
      // A combined seed list (cricket) confirms level teams itself, across sections.
      seedTies: combined
          ? const []
          : seedDecidingTies(runs, qualifyCount: qualifyCount, sectioned: section != null),
      standings: standings,
    );
  }

  Future<void> _load() async {
    final teams = await _firestoreService.fetchTeams(
      sport: widget.sport,
      category: widget.category,
      season: widget.season,
    );
    final leagueMatches = await _firestoreService.fetchMatches(
      sport: widget.sport,
      category: widget.category,
      season: widget.season,
      stage: 'league',
    );
    final tiebreakerMatches = await _firestoreService.fetchMatches(
      sport: widget.sport,
      category: widget.category,
      season: widget.season,
      stage: 'tiebreaker',
    );
    final knockoutMatches = await _firestoreService.fetchMatches(
      sport: widget.sport,
      category: widget.category,
      season: widget.season,
      stage: 'knockout',
    );

    final withSection = teams.where((t) => t.section != null).length;
    final sectioned = withSection > 0 && withSection == teams.length;

    CricketTournamentConfig? plan;
    if (_planDriven) {
      plan = await _firestoreService.watchCricketPlan(widget.category, widget.season).first;
    }
    final sectionNames = teams.map((t) => t.section).whereType<String>().toSet().toList()..sort();
    final flatQualifiers = plan?.qualifiers ?? _flatQualifyCount;
    final sectionQualifiers = plan?.qualifiers ?? 2;
    final combined = _combinedSeeding(
      planDriven: _planDriven,
      sections: sectioned ? sectionNames.length : 1,
      qualifiers: sectioned ? sectionQualifiers : flatQualifiers,
      wildcards: sectioned ? (plan?.wildcards ?? 0) : 0,
    );

    List<_SectionPanel> panels;
    if (!sectioned) {
      panels = [
        _buildPanel(
          label: null,
          section: null,
          qualifyCount: flatQualifiers,
          combined: combined,
          teams: teams,
          leagueMatches: leagueMatches,
          tiebreakerMatches: tiebreakerMatches,
        ),
      ];
    } else {
      final sections = sectionNames;
      panels = [
        for (final s in sections)
          _buildPanel(
            label: s,
            section: s,
            qualifyCount: sectionQualifiers,
            combined: combined,
            teams: teams.where((t) => t.section == s).toList(),
            leagueMatches: leagueMatchesForSection(leagueMatches, teams, s),
            tiebreakerMatches: tiebreakerMatches.where((m) => m.section == s).toList(),
          ),
      ];
    }

    if (mounted) {
      setState(() {
        _panels = panels;
        _plan = plan;
        _seedOverride = null;
        _knockoutMatches = knockoutMatches;
        // Once a bracket exists its Final format is already decided: show
        // that, not the "Single" default (picking it again would be a lie).
        if (_hasCode(knockoutMatches, 'KOF1')) {
          _bestOfThreeFinal = true;
        } else if (_hasCode(knockoutMatches, 'KOF')) {
          _bestOfThreeFinal = false;
        }
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _setFlatQualifyCount(int n) async {
    if (_flatQualifyCount == n) return;
    setState(() {
      _flatQualifyCount = n;
      _panels = null; // show the loading spinner while candidates recompute
    });
    await _load();
  }

  void _moveUp(int panelIndex, int rowIndex) {
    if (rowIndex == 0) return;
    setState(() {
      final list = _panels![panelIndex].candidates;
      final row = list.removeAt(rowIndex);
      list.insert(rowIndex - 1, row);
      _seedOverride = null;
    });
  }

  void _moveDown(int panelIndex, int rowIndex) {
    final list = _panels![panelIndex].candidates;
    if (rowIndex == list.length - 1) return;
    setState(() {
      final row = list.removeAt(rowIndex);
      list.insert(rowIndex + 1, row);
      _seedOverride = null;
    });
  }

  Future<void> _scheduleTiebreaker(int panelIndex, List<StandingRow> group, int round) async {
    if (!requireOnline(context, 'Scheduling a tie-breaker')) return;
    setState(() => _schedulingIndexes.add(panelIndex));
    try {
      final section = _panels![panelIndex].section;
      final matches = generateTiebreakerMatches(
        tiedTeams: group,
        sport: widget.sport,
        category: widget.category,
        season: widget.season,
        round: round,
        section: section,
      );
      await _firestoreService.addMatchesBatch(matches);
      _message = round > 1
          ? 'Tie-breaker Round $round scheduled — the previous round ended in another tie for these '
              'teams, so they play again. Enter the result in Admin > Matches, then come back here.'
          : 'Tie-breaker match scheduled — enter its result in Admin > Matches, then come back here.';
      await _load();
    } catch (e) {
      setState(() => _message = '$e');
    } finally {
      if (mounted) setState(() => _schedulingIndexes.remove(panelIndex));
    }
  }

  /// Schedules the Final's decider (Game 3) once a best-of-3 Final splits
  /// 1-1 — mirrors [_scheduleTiebreaker]'s "admin explicitly schedules one
  /// more match" pattern. Teams are read directly off the already-completed
  /// KOF1 (teamA/teamB are identical across the whole series by
  /// construction — see bracket_resolver.dart's _finalGames).
  Future<void> _scheduleFinalGame3() async {
    if (!requireOnline(context, 'Scheduling the decider')) return;
    final kof1 = _byCode('KOF1');
    if (kof1 == null) return;
    setState(() => _schedulingGame3 = true);
    try {
      final matchNumber =
          _knockoutMatches.map((m) => m.matchNumber).reduce((a, b) => a > b ? a : b) + 1;
      final game3 = generateFinalGame3(
        teamA: kof1.teamA,
        teamB: kof1.teamB,
        sport: widget.sport,
        category: widget.category,
        season: widget.season,
        matchNumber: matchNumber,
      );
      await _firestoreService.addMatchesBatch([game3]);
      _message = 'Decider (Game 3) scheduled — enter its result in Admin > Matches once played.';
      await _load();
    } catch (e) {
      setState(() => _message = '$e');
    } finally {
      if (mounted) setState(() => _schedulingGame3 = false);
    }
  }

  bool get _isCombined {
    final panels = _panels;
    if (panels == null || panels.isEmpty) return false;
    return _combinedSeeding(
      planDriven: _planDriven,
      sections: panels.length > 1 || panels[0].label != null ? panels.length : 1,
      qualifiers: panels[0].qualifyCount,
      wildcards: _wildcards,
    );
  }

  /// Cricket: every qualifier in seed order (section winners, runners-up, …,
  /// then wildcards), followed by wildcard candidates who missed out. Honours
  /// the admin's own reorder. [qualified] is how many of [ordered] qualify.
  ({List<SeedEntry> ordered, int qualified, Seeding base}) _combinedSeedList() {
    final panels = _panels!;
    final Seeding base;
    if (panels.length == 1 && panels[0].label == null) {
      final p = panels[0];
      base = Seeding([for (final r in p.candidates.take(p.qualifyCount)) SeedEntry(r, tier: 1)], const []);
    } else {
      final direct = <List<StandingRow>>[];
      final runners = <StandingRow?>[];
      for (final p in panels) {
        final d = p.candidates.take(p.qualifyCount).toList();
        direct.add(d);
        final ids = d.map((r) => r.teamId).toSet();
        runners.add(p.standings.where((r) => !ids.contains(r.teamId)).firstOrNull);
      }
      base = seedSectionQualifiers(
        sections: [for (final p in panels) p.label!],
        direct: direct,
        runnersUp: runners,
        wildcards: _wildcards,
      );
    }
    var ordered = [...base.seeds, ...base.out];
    final override = _seedOverride;
    if (override != null && override.length == ordered.length) {
      final byId = {for (final e in ordered) e.teamId: e};
      if (override.every(byId.containsKey)) ordered = [for (final id in override) byId[id]!];
    }
    return (ordered: ordered, qualified: base.seeds.length, base: base);
  }

  void _moveSeed(int index, int delta) {
    final list = _combinedSeedList().ordered;
    final to = index + delta;
    if (to < 0 || to >= list.length) return;
    setState(() {
      final ids = [for (final e in list) e.teamId];
      final id = ids.removeAt(index);
      ids.insert(to, id);
      _seedOverride = ids;
    });
  }

  void _showBlocked(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  String _panelPrefix(_SectionPanel panel) => panel.label == null ? '' : 'Section ${panel.label}: ';

  Future<void> _generate() async {
    if (!requireOnline(context, 'Generating the bracket')) return;
    if (_generating) return;
    final panels = _panels;
    if (panels == null) return;

    if (_planDriven) {
      final plan = _plan ?? const CricketTournamentConfig();
      final sectioned = panels.length > 1 || panels[0].label != null;
      if (!plan.knockout) {
        _showBlocked('Your Tournament Plan has no knockout stage. Turn it on in the plan first.');
        return;
      }
      if (plan.sections != (sectioned ? panels.length : 1)) {
        _showBlocked('Your Tournament Plan has ${plan.sections} '
            '${plan.sections == 1 ? 'section' : 'sections'} but the teams are in '
            '${sectioned ? panels.length : 1}. Open the Tournament Plan, fix it and save.');
        return;
      }
    } else if (panels.length > 2) {
      _showBlocked(
          'More than 2 league sections isn\'t supported yet — the knockout bracket is fixed at 4 teams.');
      return;
    }

    for (final panel in panels) {
      if (panel.candidates.length < panel.qualifyCount) {
        _showBlocked(
            '${_panelPrefix(panel)}Need at least ${panel.qualifyCount} teams with completed league matches.');
        return;
      }
      final chain = panel.chain;
      if (chain != null && chain.contestedGroup != null && chain.contestedGroupMatches.isNotEmpty) {
        final names = chain.contestedGroup!.map((r) => r.teamName).join(' vs ');
        _showBlocked('${_panelPrefix(panel)}Finish the tie-breaker for $names before generating the bracket.');
        return;
      }
    }

    final combined = _isCombined;
    if (_planDriven) {
      final qualifiers = combined ? _combinedSeedList().qualified : panels[0].qualifyCount * panels.length;
      if (!knockoutSupported(qualifiers)) {
        _showBlocked(qualifiers > maxKnockoutTeams
            ? '$qualifiers qualifying teams is too many — a knockout can have at most $maxKnockoutTeams.'
            : 'A knockout needs at least 2 qualifying teams.');
        return;
      }
      if (combined && panels.length > 1 && _combinedSeedList().qualified < panels.fold<int>(0, (n, p) => n + p.qualifyCount) + (_plan?.wildcards ?? 0)) {
        _showBlocked('Not enough teams to fill ${_plan?.wildcards ?? 0} wildcard '
            '${(_plan?.wildcards ?? 0) == 1 ? 'place' : 'places'} — every section needs more '
            'teams than it qualifies directly.');
        return;
      }
    }

    // The league must be finished for the standings to mean anything. If it
    // isn't (or no league matches exist at all), ask first — an explicit
    // override, never a silent pass.
    final unfinished = [for (final p in panels) if (!p.progress.isFinished) p];
    if (unfinished.isNotEmpty) {
      final lines = [
        for (final p in unfinished)
          p.progress.total == 0
              ? '${_panelPrefix(p)}no league matches exist.'
              : '${_panelPrefix(p)}${p.progress.remaining} of ${p.progress.total} league matches are not completed.',
      ].join('\n');
      if (!mounted) return;
      final go = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('The league isn\'t finished'),
          content: Text('$lines\n\nThe standings are not final, so the seeds could change. Finish the '
              'league first, or generate anyway if you are sure.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Generate anyway'),
            ),
          ],
        ),
      );
      if (go != true) return;
    }

    for (final panel in panels) {
      final chain = panel.chain;
      if (chain != null && chain.contestedGroup != null && chain.contestedGroupMatches.isEmpty) {
        final names = chain.contestedGroup!.map((r) => r.teamName).join(' vs ');
        if (!mounted) return;
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Teams are still tied'),
            content: Text(
              '${_panelPrefix(panel)}$names are still tied for the last spot and haven\'t played a '
              'tie-breaker. If you continue, the order currently shown above '
              'will decide who gets it.',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Generate Anyway'),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
      }
    }

    // Teams that are dead level where their order decides who plays whom must
    // be confirmed by the admin, never silently ordered by chance.
    final seedTies = [
      for (final p in panels)
        for (final run in p.seedTies) (panel: p, run: run),
    ];
    if (seedTies.isNotEmpty) {
      final lines = [
        for (final t in seedTies)
          '${_panelPrefix(t.panel)}${t.run.map((r) => r.teamName).join(' and ')} are level on points and score.',
      ].join('\n');
      if (!mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Confirm the seed order'),
          content: Text('$lines\n\nTheir order decides who plays whom in the knockout (for example who goes '
              'straight to the Final). Use the order shown on this screen? You can change it with the arrows.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Use this order'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }

    if (combined) {
      final list = _combinedSeedList();
      final groups = levelSeedGroups(list.ordered, list.qualified);
      if (groups.isNotEmpty) {
        final lines = [
          for (final g in groups) '${g.map((e) => e.teamName).join(' and ')} are level on points and run rate.',
        ].join('\n');
        if (!mounted) return;
        final ok = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Confirm the seed order'),
            content: Text('$lines\n\nTheir order decides who plays whom, who gets a bye, or who takes the '
                'last wildcard place. Use the order shown on this screen? You can change it with the arrows.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Use this order'),
              ),
            ],
          ),
        );
        if (ok != true) return;
      }
    }

    setState(() {
      _generating = true;
      _message = null;
    });

    try {
      final existing = await _firestoreService.fetchMatches(
        sport: widget.sport,
        category: widget.category,
        season: widget.season,
        stage: 'knockout',
      );
      if (existing.isNotEmpty) {
        setState(() =>
            _message = 'Knockout matches already exist — delete them first from Admin > Matches to regenerate.');
        return;
      }

      List<Match> matches;
      String? extra;
      if (combined) {
        final list = _combinedSeedList();
        final seeds = list.ordered.take(list.qualified).toList();
        if (seeds.length <= 4) {
          final rows = [for (final e in seeds) e.row];
          matches = switch (seeds.length) {
            2 => generateKnockoutMatchesForTwo(
                twoSeeds: rows,
                sport: widget.sport,
                category: widget.category,
                season: widget.season,
                bestOfThreeFinal: _bestOfThreeFinal),
            3 => generateKnockoutMatchesForThree(
                threeSeeds: rows,
                sport: widget.sport,
                category: widget.category,
                season: widget.season,
                bestOfThreeFinal: _bestOfThreeFinal),
            _ => generateKnockoutMatches(
                top4Seeds: rows,
                sport: widget.sport,
                category: widget.category,
                season: widget.season,
                bestOfThreeFinal: _bestOfThreeFinal),
          };
        } else {
          final bracket = generateKnockoutMatchesGeneric(
            seeds: [
              for (final e in seeds)
                BracketSeed(TeamRef(teamId: e.teamId, name: e.teamName), section: e.section, tier: e.tier),
            ],
            sport: widget.sport,
            category: widget.category,
            season: widget.season,
            bestOfThreeFinal: _bestOfThreeFinal,
          );
          matches = bracket.matches;
          final notes = <String>[
            if (bracket.byes.isNotEmpty)
              'Bye to the next round: ${bracket.byes.map((t) => t.name).join(', ')}.',
            if (bracket.sameSectionMatches > 0)
              '${bracket.sameSectionMatches} first-round '
                  '${bracket.sameSectionMatches == 1 ? 'match has' : 'matches have'} two teams from the '
                  'same section — it could not be avoided.',
          ];
          extra = notes.isEmpty ? null : notes.join(' ');
        }
      } else if (panels.length == 1) {
        // Non-sectioned: admin-chosen qualifier count decides the shape.
        final seeds = panels[0].candidates.take(panels[0].qualifyCount).toList();
        matches = switch (panels[0].qualifyCount) {
          2 => generateKnockoutMatchesForTwo(
              twoSeeds: seeds,
              sport: widget.sport,
              category: widget.category,
              season: widget.season,
              bestOfThreeFinal: _bestOfThreeFinal),
          3 => generateKnockoutMatchesForThree(
              threeSeeds: seeds,
              sport: widget.sport,
              category: widget.category,
              season: widget.season,
              bestOfThreeFinal: _bestOfThreeFinal),
          _ => generateKnockoutMatches(
              top4Seeds: seeds,
              sport: widget.sport,
              category: widget.category,
              season: widget.season,
              bestOfThreeFinal: _bestOfThreeFinal),
        };
      } else {
        // Sectioned (always exactly 2 sections, 2 qualifiers each, guarded
        // above): seed 1 = Section A's 1st, seed 2 = Section B's 1st, seed 3
        // = Section A's 2nd, seed 4 = Section B's 2nd — so KO1 and KO2 each
        // pit different sections against each other rather than a
        // same-section rematch in the very first knockout round.
        final top4Seeds = [
          panels[0].candidates[0],
          panels[1].candidates[0],
          panels[0].candidates[1],
          panels[1].candidates[1],
        ];
        matches = generateKnockoutMatches(
          top4Seeds: top4Seeds,
          sport: widget.sport,
          category: widget.category,
          season: widget.season,
          bestOfThreeFinal: _bestOfThreeFinal,
        );
      }
      // Cricket: rounds the plan plays as Best of 3 / 5 become one match per
      // game, all created now (the ones nobody needs get marked later).
      final plan = _plan;
      if (_planDriven && plan != null) {
        matches = expandKnockoutSeries(
          matches,
          plan.seriesByMatchCode([for (final m in matches) m.matchCode]),
        );
      }
      await _firestoreService.addMatchesBatch(matches);

      setState(() => _message =
          'Knockout bracket generated! 🏆 On to the playoffs.${extra == null ? '' : ' $extra'}');
    } catch (e) {
      setState(() => _message = '$e');
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final panels = _panels;
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Generate Knockout Bracket')),
      body: panels == null
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_planDriven)
                    _PlanSummaryCard(plan: _plan ?? const CricketTournamentConfig(), panels: panels)
                  else ...[
                  if (panels.length == 1 && panels[0].label == null) ...[
                    Text('Teams qualifying to the knockout stage', style: textTheme.titleSmall),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      'Pick how many teams advance — e.g. drop to 2 or 3 if a team withdrew '
                      'and the usual top 4 no longer makes sense.',
                      style: textTheme.bodySmall,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    SegmentedButton<int>(
                      segments: const [
                        ButtonSegment(value: 2, label: Text('2')),
                        ButtonSegment(value: 3, label: Text('3')),
                        ButtonSegment(value: 4, label: Text('4')),
                      ],
                      selected: {_flatQualifyCount},
                      onSelectionChanged: (selection) => _setFlatQualifyCount(selection.first),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                  ],
                  Text('Final format', style: textTheme.titleSmall),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    'Best of 3 plays the Final as up to 3 separate matches — whoever wins 2 is champion.',
                    style: textTheme.bodySmall,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: false, label: Text('Single')),
                      ButtonSegment(value: true, label: Text('Best of 3')),
                    ],
                    selected: {_bestOfThreeFinal},
                    onSelectionChanged: (selection) => setState(() => _bestOfThreeFinal = selection.first),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  ],
                  for (var p = 0; p < panels.length; p++) ...[
                    _SectionPanelView(
                      panel: panels[p],
                      planDriven: _planDriven && _isCombined,
                      scheduling: _schedulingIndexes.contains(p),
                      onMoveUp: (row) => _moveUp(p, row),
                      onMoveDown: (row) => _moveDown(p, row),
                      onScheduleTiebreaker: (group, round) => _scheduleTiebreaker(p, group, round),
                    ),
                    if (p < panels.length - 1) const SizedBox(height: AppSpacing.lg),
                  ],
                  if (_isCombined && panels.length > 1 || (_isCombined && panels[0].label != null)) ...[
                    const SizedBox(height: AppSpacing.lg),
                    _SeedOrderCard(
                      seeds: _combinedSeedList().ordered,
                      qualified: _combinedSeedList().qualified,
                      onMove: _moveSeed,
                    ),
                  ],
                  const SizedBox(height: AppSpacing.lg),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      icon: _generating
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                            )
                          : const Icon(Icons.account_tree_outlined),
                      label: Text(_generating ? 'Generating...' : 'Generate Bracket'),
                      onPressed: _generating ? null : _generate,
                    ),
                  ),
                  if (_message != null)
                    Padding(
                      padding: const EdgeInsets.only(top: AppSpacing.md),
                      child: Container(
                        padding: const EdgeInsets.all(AppSpacing.sm),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                        ),
                        child: Text(_message!),
                      ),
                    ),
                  if (_needsFinalGame3)
                    Padding(
                      padding: const EdgeInsets.only(top: AppSpacing.md),
                      child: _DeciderActionCard(
                        teamNames: '${_byCode('KOF1')!.teamA.name} vs ${_byCode('KOF1')!.teamB.name}',
                        loading: _schedulingGame3,
                        onTap: _schedulingGame3 ? null : _scheduleFinalGame3,
                      ),
                    ),
                  const SizedBox(height: AppSpacing.lg),
                  TextButton(
                    onPressed: () => context.push('/bracket?sport=${widget.sport}&category=${widget.category}'), // season carried via router's active SeasonState
                    child: const Text('View bracket'),
                  ),
                ],
              ),
            ),
    );
  }
}

/// Renders one [_SectionPanel]'s candidate list — the confirm-seed-order
/// list, tie warnings, and tie-breaker action, unchanged from the original
/// single-table screen except every "4"/"top 4" is now [panel.qualifyCount].
class _SectionPanelView extends StatelessWidget {
  final _SectionPanel panel;

  /// Cricket: sections feed one combined seed list, so a section's own header
  /// must not describe a flat 2/3/4-team bracket.
  final bool planDriven;
  final bool scheduling;
  final void Function(int rowIndex) onMoveUp;
  final void Function(int rowIndex) onMoveDown;
  final void Function(List<StandingRow> group, int round) onScheduleTiebreaker;

  const _SectionPanelView({
    required this.panel,
    this.planDriven = false,
    required this.scheduling,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onScheduleTiebreaker,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final candidates = panel.candidates;
    final qualifyCount = panel.qualifyCount;
    final chain = panel.chain;
    final hasExtras = candidates.length > qualifyCount;
    final hasTieWithinCutoff = candidates.take(qualifyCount).any((r) => r.tiedWithAnother);
    final contestedGroup = chain?.contestedGroup;
    final contestedInProgress = contestedGroup != null && chain!.contestedGroupMatches.isNotEmpty;
    final contestStart = contestedGroup == null ? null : candidates.indexOf(contestedGroup.first);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (panel.label != null)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.xs),
            child: Text('Section ${panel.label}', style: textTheme.titleMedium),
          ),
        if (!panel.progress.isFinished)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Text(
              panel.progress.total == 0
                  ? 'No league matches exist for this ${panel.label == null ? 'category' : 'section'} yet.'
                  : 'League not finished: ${panel.progress.completed} of ${panel.progress.total} matches played. '
                      'The standings below are not final.',
              style: TextStyle(color: AppColors.warningAmber, fontWeight: FontWeight.w600),
            ),
          ),
        Text(planDriven && panel.label != null
            ? 'Confirm this section\'s order (best first):'
            : 'Confirm seed order ${switch (qualifyCount) {
          2 => '(Seed 1 vs 2, straight to the Final)',
          3 => '(Seed 1 gets a bye; Seed 2 vs 3 for the other Final spot)',
          4 => '(Seed 1 vs 2, Seed 3 vs 4)',
          _ => '(best first — the top seeds get the byes)',
        }}:', style: textTheme.titleSmall),
        if (hasExtras)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Text(
              'Several teams are tied for the last spot. Schedule a tie-breaker '
              'match below, or use the arrows to move whichever team should take '
              'the last qualifying spot to the top of the list — anyone left below the line is out.',
              style: TextStyle(color: AppColors.warningAmber, fontWeight: FontWeight.w600),
            ),
          )
        else if (panel.seedTies.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Text(
              '${panel.seedTies.map((run) => run.map((r) => r.teamName).join(' and ')).join('; ')} '
              'are dead level on points and total score. This doesn\'t change who qualifies, but '
              'their order decides who plays whom in the bracket. Set the order with the arrows — '
              'you will be asked to confirm it when you generate.',
              style: TextStyle(color: AppColors.warningAmber, fontWeight: FontWeight.w600),
            ),
          )
        else if (hasTieWithinCutoff)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Text(
              'Two or more teams above (highlighted) are dead level on points and '
              "total score. This doesn't change who qualifies or who they play, "
              "so it's fine to generate as-is.",
              style: TextStyle(color: AppColors.warningAmber, fontWeight: FontWeight.w600),
            ),
          ),
        const SizedBox(height: AppSpacing.sm + 4),
        for (var i = 0; i < candidates.length; i++) ...[
          if (contestStart != null && i == contestStart)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
              child: Row(
                children: [
                  Expanded(child: Divider(color: AppColors.warningAmber)),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                    child: Text(
                      'CONTESTING LAST SPOT',
                      style: textTheme.labelSmall?.copyWith(color: AppColors.warningAmber, letterSpacing: 0.6),
                    ),
                  ),
                  Expanded(child: Divider(color: AppColors.warningAmber)),
                ],
              ),
            )
          else if (contestStart == null && hasExtras && i == qualifyCount)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.sm),
              child: Divider(thickness: 2),
            ),
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.xs + 2),
            child: Card(
              color: contestStart != null && i >= contestStart
                  ? AppColors.warningAmber.withValues(alpha: 0.12)
                  : (i >= qualifyCount
                      ? scheme.surfaceContainerHighest
                      : (candidates[i].tiedWithAnother
                          ? AppColors.warningAmber.withValues(alpha: 0.12)
                          : null)),
              child: ListTile(
                leading: CircleAvatar(
                  child: Text(
                    contestStart != null && i >= contestStart
                        ? '—'
                        : (i < qualifyCount ? '${i + 1}' : '—'),
                  ),
                ),
                title: Text(candidates[i].teamName),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${candidates[i].points} pts · ${candidates[i].nrr == null ? '${candidates[i].pointsScored} scored' : 'NRR ${candidates[i].nrr! >= 0 ? '+' : '−'}${candidates[i].nrr!.abs().toStringAsFixed(3)}'} (league)'
                      '${contestStart != null && i >= contestStart ? " — contesting" : (contestStart == null && i >= qualifyCount ? " — OUT" : "")}',
                    ),
                    if (chain?.lastRoundStats[candidates[i].teamId] case final tb?)
                      Text(
                        'Tie-breaker: ${tb.points} pts · ${tb.pointsScored} scored',
                        style: TextStyle(color: AppColors.warningAmber),
                      ),
                  ],
                ),
                isThreeLine: chain?.lastRoundStats.containsKey(candidates[i].teamId) ?? false,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(icon: const Icon(Icons.arrow_upward), onPressed: () => onMoveUp(i)),
                    IconButton(icon: const Icon(Icons.arrow_downward), onPressed: () => onMoveDown(i)),
                  ],
                ),
              ),
            ),
          ),
        ],
        if (contestedGroup != null && !contestedInProgress)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: _TiebreakerActionCard(
              teamNames: contestedGroup.map((r) => r.teamName).join(' vs '),
              round: chain!.nextRound,
              loading: scheduling,
              onTap: scheduling ? null : () => onScheduleTiebreaker(contestedGroup, chain.nextRound),
            ),
          ),
        if (contestedGroup != null && contestedInProgress)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: AppColors.warningAmber.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(color: AppColors.warningAmber.withValues(alpha: 0.4)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.hourglass_top_rounded, color: AppColors.warningAmber),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      'Tie-breaker${chain.nextRound > 1 ? ' Round ${chain.nextRound}' : ''} '
                      'in progress for ${contestedGroup.map((r) => r.teamName).join(' vs ')} — '
                      'enter its result in Admin > Matches, then come back here.',
                      style: TextStyle(color: AppColors.warningAmber, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// Same card treatment as [_TiebreakerActionCard] below, for the other
/// on-demand extra match this screen can schedule: a best-of-3 Final's
/// decider (Game 3), shown only once Games 1 and 2 have split 1-1 (see
/// [_GenerateBracketScreenState._needsFinalGame3]).
class _DeciderActionCard extends StatelessWidget {
  final String teamNames;
  final bool loading;
  final VoidCallback? onTap;

  const _DeciderActionCard({required this.teamNames, required this.loading, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Material(
      color: AppColors.warningAmber.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.md),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Row(
            children: [
              CircleAvatar(
                backgroundColor: AppColors.warningAmber.withValues(alpha: 0.2),
                child: const Icon(Icons.sports_tennis, color: AppColors.warningAmber),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Schedule Decider — Game 3',
                      style: textTheme.titleSmall
                          ?.copyWith(color: AppColors.warningAmber, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 2),
                    Text(teamNames, style: textTheme.bodySmall),
                    const SizedBox(height: 2),
                    Text(
                      'The Final split 1-1 — these teams play a decider.',
                      style: textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic),
                    ),
                  ],
                ),
              ),
              if (loading)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.warningAmber),
                )
              else
                const Icon(Icons.chevron_right, color: AppColors.warningAmber),
            ],
          ),
        ),
      ),
    );
  }
}

/// A modern, clearly-tappable action card for scheduling a tie-breaker match
/// — replaces a plain OutlinedButton whose single-line label (icon + "Schedule
/// Tie-Breaker Match: A vs B") read more like a wall of text than a button.
class _TiebreakerActionCard extends StatelessWidget {
  final String teamNames;
  final int round;
  final bool loading;
  final VoidCallback? onTap;

  const _TiebreakerActionCard({
    required this.teamNames,
    required this.round,
    required this.loading,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Material(
      color: AppColors.warningAmber.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.md),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Row(
            children: [
              CircleAvatar(
                backgroundColor: AppColors.warningAmber.withValues(alpha: 0.2),
                child: const Icon(Icons.sports_tennis, color: AppColors.warningAmber),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      round > 1 ? 'Schedule Tie-Breaker — Round $round' : 'Schedule Tie-Breaker Match',
                      style: textTheme.titleSmall
                          ?.copyWith(color: AppColors.warningAmber, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 2),
                    Text(teamNames, style: textTheme.bodySmall),
                    if (round > 1) ...[
                      const SizedBox(height: 2),
                      Text(
                        'Round ${round - 1} ended level — these teams play again.',
                        style: textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic),
                      ),
                    ],
                  ],
                ),
              ),
              if (loading)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.warningAmber),
                )
              else
                const Icon(Icons.chevron_right, color: AppColors.warningAmber),
            ],
          ),
        ),
      ),
    );
  }
}


/// Cricket: what the Tournament Plan decided, so it is clear where the
/// qualifier count and Final format come from (they are not picked here).
class _PlanSummaryCard extends StatelessWidget {
  final CricketTournamentConfig plan;
  final List<_SectionPanel> panels;

  const _PlanSummaryCard({required this.plan, required this.panels});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final sectioned = panels.length > 1 || panels[0].label != null;
    final direct = sectioned ? plan.qualifiers * panels.length : plan.qualifiers;
    final wildcards = sectioned ? plan.wildcards : 0;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: AppSpacing.lg),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('From your Tournament Plan', style: textTheme.titleSmall),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '${direct + wildcards} teams qualify'
            '${sectioned ? ' (${plan.qualifiers} per section${wildcards > 0 ? ' + $wildcards wildcard' : ''})' : ''}. '
            '${_seriesSummary(plan, direct + wildcards)}. '
            'To change this, edit the plan.',
            style: textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }
}

/// "Every round: single match" or "Semifinal Best of 3, Final Best of 5".
String _seriesSummary(CricketTournamentConfig plan, int teams) {
  final parts = [
    for (final st in knockoutStagesFor(teams))
      if (plan.bestOf(st) > 1) '${st.label} ${seriesLabel(plan.bestOf(st))}',
  ];
  return parts.isEmpty ? 'Every round: single match' : 'Rounds: ${parts.join(', ')}';
}

/// Cricket: the one combined seed list across sections — section winners,
/// runners-up and so on, then wildcards. The admin can reorder it; the line
/// shows who is in and who is out.
class _SeedOrderCard extends StatelessWidget {
  final List<SeedEntry> seeds;
  final int qualified;
  final void Function(int index, int delta) onMove;

  const _SeedOrderCard({required this.seeds, required this.qualified, required this.onMove});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Knockout seed order', style: textTheme.titleMedium),
        const SizedBox(height: AppSpacing.xs),
        Text(
          'Section winners first, then runners-up, then wildcards. Seed 1 is the best. Teams from '
          'the same section are kept apart in the first round where possible.',
          style: textTheme.bodySmall,
        ),
        const SizedBox(height: AppSpacing.sm),
        for (var i = 0; i < seeds.length; i++) ...[
          if (i == qualified && i < seeds.length)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
              child: Text('NOT QUALIFYING (wildcard candidates)',
                  style: textTheme.labelSmall?.copyWith(color: AppColors.warningAmber, letterSpacing: 0.6)),
            ),
          Card(
            color: i >= qualified ? scheme.surfaceContainerHighest : null,
            child: ListTile(
              dense: true,
              leading: CircleAvatar(radius: 14, child: Text(i < qualified ? '${i + 1}' : '—')),
              title: Text(seeds[i].teamName),
              subtitle: Text(
                'Section ${seeds[i].section} · ${seeds[i].wildcard ? 'wildcard' : (seeds[i].tier == 1 ? 'winner' : 'place ${seeds[i].tier}')} · '
                '${seeds[i].row.points} pts'
                '${seeds[i].row.nrr == null ? '' : ' · NRR ${seeds[i].row.nrr! >= 0 ? '+' : '−'}${seeds[i].row.nrr!.abs().toStringAsFixed(3)}'}',
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(icon: const Icon(Icons.arrow_upward), onPressed: () => onMove(i, -1)),
                  IconButton(icon: const Icon(Icons.arrow_downward), onPressed: () => onMove(i, 1)),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}
