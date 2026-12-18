import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/cricket/cricket_rules.dart';
import '../../core/cricket/cricket_toss.dart';
import '../../core/cricket/knockout_series.dart';
import '../../core/cricket/match_display.dart';
import '../../core/cricket/match_scoring.dart';
import '../../core/cricket/setup_guard.dart';
import '../../core/cricket/special_result.dart';
import '../../core/cricket/rules_summary.dart';
import '../../core/cricket/tournament_plan.dart';
import '../../core/design/app_colors.dart';
import '../../core/design/app_radius.dart';
import '../../core/design/app_spacing.dart';
import '../../models/match.dart';
import '../../models/player.dart';
import '../../models/team.dart';
import '../../services/cricket_special_result.dart';
import '../../services/firestore_service.dart';
import '../../widgets/cricket_rules_form.dart';

/// Admin page for one cricket match. This phase covers match *setup* — the
/// rules this match will use, who is playing for each side, the toss, and the
/// schedule/venue. Live scoring is added on top of this screen next.
class AdminCricketMatchScreen extends StatefulWidget {
  final String matchId;

  /// For tests; the app uses the shared Firestore.
  final FirestoreService? service;

  const AdminCricketMatchScreen({super.key, required this.matchId, this.service});

  @override
  State<AdminCricketMatchScreen> createState() => _AdminCricketMatchScreenState();
}

class _AdminCricketMatchScreenState extends State<AdminCricketMatchScreen> {
  late final _firestoreService = widget.service ?? FirestoreService();
  late final _matchStream = _firestoreService.watchMatch(widget.matchId);
  final _venueController = TextEditingController();

  Stream<Team?>? _teamAStream;
  Stream<Team?>? _teamBStream;
  CricketRules? _defaultRules;

  // Working copy of the setup, initialised once from the saved match.
  CricketRules? _rules;
  Set<String>? _selectedA;
  Set<String>? _selectedB;
  CricketToss? _toss;
  bool _initialised = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _firestoreService.watchCricketRules().first.then((r) {
      if (mounted) setState(() => _defaultRules = r);
    });
  }

  @override
  void dispose() {
    _venueController.dispose();
    super.dispose();
  }

  void _say(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  /// Saved lineup if there is one; otherwise the first [limit] active players
  /// so the common case (everyone turns up) is a single tap on Save.
  Set<String> _initialSelection(List<String> saved, Team team, int limit) {
    final active = team.activePlayers.map((p) => p.id).toSet();
    if (saved.isNotEmpty) return saved.where(active.contains).toSet();
    return team.activePlayers.take(limit).map((p) => p.id).toSet();
  }

  Future<void> _editRules() async {
    var draft = _rules!;
    final picked = await showModalBottomSheet<CricketRules>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.9,
        maxChildSize: 0.95,
        builder: (context, scrollController) => Column(
          children: [
            Expanded(
              child: ListView(
                controller: scrollController,
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                children: [
                  Text('Rules for this match', style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: AppSpacing.xs),
                  Text('Only this match changes — the tournament default stays as it is.',
                      style: Theme.of(context).textTheme.bodySmall),
                  CricketRulesForm(initial: draft, onChanged: (r) => draft = r),
                ],
              ),
            ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(context, draft),
                    child: const Text('Use these rules'),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (picked != null) setState(() => _rules = picked);
  }

  Future<void> _save(Match match, Team? teamA, Team? teamB) async {
    final rules = _rules!;
    List<String> ordered(Team? t, Set<String>? sel) =>
        t == null || sel == null ? const [] : [for (final p in t.players) if (sel.contains(p.id)) p.id];
    final lineupA = ordered(teamA, _selectedA);
    final lineupB = ordered(teamB, _selectedB);

    // Once scoring has started, a change can break the scorecard: check first.
    final started = match.innings.isNotEmpty;
    final finished = match.status == MatchStatus.completed;
    if (started || finished) {
      List<LoggedEvent> events = const [];
      var couldNotCheck = false;
      try {
        events = await _firestoreService.watchBalls(match.id).first.timeout(const Duration(seconds: 8));
      } catch (_) {
        couldNotCheck = true;
      }
      final names = playerNameLookup(teamA, teamB);
      final check = checkSetupChange(
        started: started,
        finished: finished,
        oldRules: match.rules,
        newRules: rules,
        oldToss: match.toss,
        newToss: _toss,
        oldLineupA: match.lineupA,
        oldLineupB: match.lineupB,
        newLineupA: lineupA,
        newLineupB: lineupB,
        starts: [for (final r in match.innings) r.start],
        events: events,
        nameOf: names,
      );
      if (!mounted) return;
      if (check.blockers.isNotEmpty) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('This change can\'t be saved'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [for (final b in check.blockers) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(b))],
            ),
            actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
          ),
        );
        return;
      }
      final warnings = [
        ...check.warnings,
        if (couldNotCheck) 'The ball log could not be read, so the squad change could not be checked.',
      ];
      if (warnings.isNotEmpty) {
        final ok = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Change a match that has started?'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [for (final w in warnings) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(w))],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Save anyway')),
            ],
          ),
        );
        if (ok != true) return;
      }
    }

    setState(() => _saving = true);
    try {
      await _firestoreService.saveCricketSetup(
        match.id,
        rules: rules,
        lineupA: lineupA,
        lineupB: lineupB,
        toss: _toss,
      );
      _say('Match setup saved.');
    } catch (e) {
      _say('$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickSchedule(Match match) async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: match.scheduledAt ?? now,
      firstDate: now.subtract(const Duration(days: 365)),
      lastDate: now.add(const Duration(days: 365 * 2)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(match.scheduledAt ?? now),
    );
    if (time == null) return;
    try {
      await _firestoreService.setMatchSchedule(
          widget.matchId, DateTime(date.year, date.month, date.day, time.hour, time.minute));
    } catch (e) {
      _say('$e');
    }
  }

  Future<void> _saveVenue() async {
    final v = _venueController.text.trim();
    try {
      await _firestoreService.updateMatch(widget.matchId, {'venue': v.isEmpty ? null : v});
      _say('Venue saved.');
    } catch (e) {
      _say('$e');
    }
  }


  /// Runs a result-saving action, then shows its outcome.
  Future<void> _record(Future<String?> Function() action, String done) async {
    try {
      final problem = await action();
      _say(problem ?? done);
    } catch (e) {
      _say('$e');
    }
  }

  Future<void> _noResult(Match match) async {
    final problem = noResultProblem(match);
    if (problem != null) {
      _say(problem);
      return;
    }
    final reason = await showDialog<String>(
      context: context,
      builder: (context) => _NoResultDialog(points: _rules?.pointsNoResult ?? 1),
    );
    if (reason == null) return;
    await _record(() => recordNoResult(_firestoreService, match, reason: reason), 'Saved as no result.');
  }

  Future<void> _walkover(Match match) async {
    final problem = walkoverProblem(match);
    if (problem != null) {
      _say(problem);
      return;
    }
    final pick = await showDialog<({String winner, String reason})>(
      context: context,
      builder: (context) => _WalkoverDialog(
        nameA: match.teamA.name ?? 'Team A',
        nameB: match.teamB.name ?? 'Team B',
        points: _rules?.pointsWin ?? 2,
        knockout: match.stage == MatchStage.knockout,
      ),
    );
    if (pick == null) return;
    await _record(
      () => recordWalkover(_firestoreService, match, pick.winner, reason: pick.reason),
      'Walkover saved.',
    );
  }

  Future<void> _undoSpecial(Match match) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Take this result back?'),
        content: Text(match.stage == MatchStage.knockout
            ? 'The match goes back to not played, and the winner is removed from the next round.'
            : 'The match goes back to not played, and its points are removed from the table.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Take it back')),
        ],
      ),
    );
    if (ok != true) return;
    await _record(() => undoSpecialResult(_firestoreService, match), 'Result taken back.');
  }

  /// Switches a "not needed" series game back on, e.g. to play it for fun.
  Future<void> _playAnyway(Match match) async {
    await _record(() async {
      await _firestoreService.updateMatch(match.id, {'seriesVoid': false, 'seriesKeep': true});
      return null;
    }, 'This game is back on — you can play it now.');
  }

  static String? _withName(String team, String? warning) => warning == null ? null : '$team: $warning';

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Match?>(
      stream: _matchStream,
      builder: (context, snapshot) {
        final match = snapshot.data;
        if (match == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('Cricket match')),
            body: Center(
              child: snapshot.connectionState == ConnectionState.active
                  ? const Text('This match no longer exists.')
                  : const CircularProgressIndicator(),
            ),
          );
        }
        _teamAStream ??= match.teamA.teamId == null ? null : _firestoreService.watchTeam(match.teamA.teamId!);
        _teamBStream ??= match.teamB.teamId == null ? null : _firestoreService.watchTeam(match.teamB.teamId!);

        if (!_initialised && _defaultRules != null) {
          _initialised = true;
          _rules = match.rules ?? _defaultRules;
          _toss = match.toss;
          _venueController.text = match.venue ?? '';
        }

        return StreamBuilder<Team?>(
          stream: _teamAStream,
          builder: (context, aSnap) => StreamBuilder<Team?>(
            stream: _teamBStream,
            builder: (context, bSnap) => _buildPage(context, match, aSnap.data, bSnap.data),
          ),
        );
      },
    );
  }

  Widget _buildPage(BuildContext context, Match match, Team? teamA, Team? teamB) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final rules = _rules;

    if (rules == null) {
      return Scaffold(
        appBar: AppBar(title: Text(match.label)),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    if (teamA != null) _selectedA ??= _initialSelection(match.lineupA, teamA, rules.squadSize);
    if (teamB != null) _selectedB ??= _initialSelection(match.lineupB, teamB, rules.squadSize);

    final nameA = match.teamA.name ?? 'Team A';
    final nameB = match.teamB.name ?? 'Team B';
    final problems = [
      if (teamA != null && _selectedA != null)
        ...squadProblems(selectedCount: _selectedA!.length, rules: rules, teamName: nameA),
      if (teamB != null && _selectedB != null)
        ...squadProblems(selectedCount: _selectedB!.length, rules: rules, teamName: nameB),
    ];
    // Heads-up only — never blocks saving.
    final warnings = <String>[
      if (teamA != null && teamB != null && _selectedA != null && _selectedB != null &&
          _selectedA!.length >= 2 && _selectedB!.length >= 2)
        ?unequalSquadsWarning(
          nameA: nameA,
          countA: _selectedA!.length,
          nameB: nameB,
          countB: _selectedB!.length,
        ),
      if (teamA != null && _selectedA != null && _selectedA!.length >= 2)
        ?_withName(nameA, bowlerSupplyWarning(squadCount: _selectedA!.length, rules: rules)),
      if (teamB != null && _selectedB != null && _selectedB!.length >= 2)
        ?_withName(nameB, bowlerSupplyWarning(squadCount: _selectedB!.length, rules: rules)),
    ];
    final teamsKnown = teamA != null && teamB != null;
    final canSave = teamsKnown && problems.isEmpty && !_saving;
    final saved = match.rules != null && match.toss != null && match.lineupA.isNotEmpty && match.lineupB.isNotEmpty;

    Widget card(String title, List<Widget> children) => Card(
          margin: const EdgeInsets.only(bottom: AppSpacing.md),
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: textTheme.titleMedium),
                const SizedBox(height: AppSpacing.sm),
                ...children,
              ],
            ),
          ),
        );

    Widget squad(String title, Team? team, Set<String>? selected, void Function(Set<String>) onChange) {
      if (team == null) {
        return Text('$title: team not decided yet.', style: textTheme.bodySmall);
      }
      final players = team.activePlayers;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: textTheme.titleSmall)),
              Text('${selected?.length ?? 0} of ${rules.squadSize}', style: textTheme.bodySmall),
            ],
          ),
          if (players.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
              child: Row(
                children: [
                  const Expanded(child: Text('No players on this team yet.')),
                  TextButton(
                    onPressed: () => context.push('/admin/teams/${team.id}/players'),
                    child: const Text('Add players'),
                  ),
                ],
              ),
            )
          else
            for (final Player p in players)
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(p.name),
                subtitle: p.role == null ? null : Text(p.role!.label),
                value: selected?.contains(p.id) ?? false,
                onChanged: (on) {
                  final next = {...?selected};
                  on == true ? next.add(p.id) : next.remove(p.id);
                  onChange(next);
                },
              ),
        ],
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(match.label)),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.md),
        children: [
          Text('$nameA  vs  $nameB', style: textTheme.titleLarge),
          const SizedBox(height: AppSpacing.md),
          if (isGameVoid(match))
            card('Not needed', [
              Text(
                'This series has already been won, so this game does not need to be played. '
                'It stays here, and nothing is lost.',
                style: textTheme.bodyMedium,
              ),
              const SizedBox(height: AppSpacing.sm),
              OutlinedButton.icon(
                icon: const Icon(Icons.play_arrow_outlined),
                label: const Text('Play this game anyway'),
                onPressed: () => _playAnyway(match),
              ),
            ]),
          card('Live scoring', [
            if (match.resultText != null)
              Text(match.resultText!, style: textTheme.titleMedium)
            else if (match.summaryText != null)
              Text(match.summaryText!, style: textTheme.titleMedium)
            else
              Text(saved ? 'Ready to start.' : 'Save the rules, both squads and the toss first (below).',
                  style: textTheme.bodyMedium),
            const SizedBox(height: AppSpacing.sm),
            FilledButton.icon(
              icon: const Icon(Icons.sports_cricket),
              label: Text(match.status == MatchStatus.completed
                  ? 'View scoring'
                  : match.innings.isEmpty
                      ? 'Start scoring'
                      : 'Continue scoring'),
              onPressed: saved && !isGameVoid(match)
                  ? () => context.push('/admin/matches/${match.id}/score')
                  : null,
            ),
            if (saved && match.innings.isNotEmpty && match.status != MatchStatus.completed)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Text('Scoring uses the saved setup — save any changes below first.',
                    style: textTheme.bodySmall),
              ),
          ]),
          if ((match.status != MatchStatus.completed || match.resultType != null) && !isGameVoid(match))
            card('Not played normally?', [
              if (match.resultType != null) ...[
                Text(
                  match.resultType == ResultType.walkover
                      ? 'This match was given as a walkover.'
                      : 'This match was called off with no result.',
                  style: textTheme.bodyMedium,
                ),
                const SizedBox(height: AppSpacing.sm),
                OutlinedButton.icon(
                  icon: const Icon(Icons.undo),
                  label: const Text('Take this result back'),
                  onPressed: () => _undoSpecial(match),
                ),
              ] else ...[
                Text(
                  match.stage == MatchStage.knockout
                      ? 'If a team does not turn up, give the other team a walkover.'
                      : 'Called off, or a team did not turn up? Finish the match without scoring it.',
                  style: textTheme.bodySmall,
                ),
                const SizedBox(height: AppSpacing.sm),
                Wrap(
                  spacing: AppSpacing.sm,
                  children: [
                    if (match.stage != MatchStage.knockout)
                      OutlinedButton.icon(
                        icon: const Icon(Icons.cloud_off_outlined),
                        label: const Text('No result'),
                        onPressed: () => _noResult(match),
                      ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.flag_outlined),
                      label: const Text('Walkover'),
                      onPressed: () => _walkover(match),
                    ),
                  ],
                ),
              ],
            ]),
          if (match.status != MatchStatus.upcoming)
            Container(
              margin: const EdgeInsets.only(bottom: AppSpacing.md),
              padding: const EdgeInsets.all(AppSpacing.sm),
              decoration: BoxDecoration(
                color: AppColors.warningAmber.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppRadius.sm),
              ),
              child: const Text('This match has already started — changing rules or squads now '
                  'can change its scorecard.'),
            ),
          card('Rules', [
            Text(rulesSummary(rules), style: textTheme.bodyMedium),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.tune),
                  label: const Text('Change for this match'),
                  onPressed: _editRules,
                ),
                if (_defaultRules != null)
                  TextButton(
                    onPressed: () => setState(() => _rules = _defaultRules),
                    child: const Text('Use tournament default'),
                  ),
              ],
            ),
          ]),
          card('Playing squads', [
            if (!teamsKnown)
              Text('Both teams must be decided before you can pick squads.', style: textTheme.bodySmall),
            squad(nameA, teamA, _selectedA, (s) => setState(() => _selectedA = s)),
            const SizedBox(height: AppSpacing.md),
            squad(nameB, teamB, _selectedB, (s) => setState(() => _selectedB = s)),
            for (final p in problems)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Text(p, style: textTheme.bodySmall?.copyWith(color: scheme.error)),
              ),
            for (final w in warnings)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Text('⚠ $w', style: textTheme.bodySmall?.copyWith(color: AppColors.warningAmber)),
              ),
          ]),
          card('Toss', [
            Text('Toss won by', style: textTheme.bodySmall),
            Wrap(
              spacing: AppSpacing.sm,
              children: [
                for (final side in const ['A', 'B'])
                  ChoiceChip(
                    label: Text(side == 'A' ? nameA : nameB),
                    selected: _toss?.winner == side,
                    onSelected: (_) => setState(
                        () => _toss = CricketToss(winner: side, elected: _toss?.elected ?? 'bat')),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Text('Chose to', style: textTheme.bodySmall),
            Wrap(
              spacing: AppSpacing.sm,
              children: [
                for (final choice in const ['bat', 'bowl'])
                  ChoiceChip(
                    label: Text(choice == 'bat' ? 'Bat first' : 'Bowl first'),
                    selected: _toss?.elected == choice,
                    onSelected: _toss == null
                        ? null
                        : (_) => setState(
                            () => _toss = CricketToss(winner: _toss!.winner, elected: choice)),
                  ),
              ],
            ),
            if (_toss != null)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.sm),
                child: Text(
                  '${_toss!.battingFirstSide == 'A' ? nameA : nameB} will bat first.',
                  style: textTheme.bodyMedium,
                ),
              ),
          ]),
          card('Schedule & venue', [
            Row(
              children: [
                Expanded(
                  child: Text(match.scheduledAt == null
                      ? 'Not scheduled'
                      : DateFormat('MMM d, y — h:mm a').format(match.scheduledAt!)),
                ),
                OutlinedButton(
                  onPressed: () => _pickSchedule(match),
                  child: Text(match.scheduledAt == null ? 'Set' : 'Change'),
                ),
                if (match.scheduledAt != null)
                  TextButton(
                    onPressed: () => _firestoreService.setMatchSchedule(widget.matchId, null),
                    child: const Text('Clear'),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              controller: _venueController,
              decoration: const InputDecoration(labelText: 'Ground / venue (optional)'),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(onPressed: _saveVenue, child: const Text('Save venue')),
            ),
          ]),
          FilledButton.icon(
            icon: const Icon(Icons.check),
            label: Text(_saving ? 'Saving…' : 'Save match setup'),
            onPressed: canSave ? () => _save(match, teamA, teamB) : null,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            saved
                ? 'Setup saved. Use "Start scoring" at the top to score the match ball by ball.'
                : 'Pick rules, both squads and the toss, then save.',
            style: textTheme.bodySmall,
          ),
          const SizedBox(height: AppSpacing.xl),
        ],
      ),
    );
  }
}

/// Asks for an optional reason; pops the reason text (maybe empty), or null on cancel.
class _NoResultDialog extends StatefulWidget {
  final int points;

  const _NoResultDialog({required this.points});

  @override
  State<_NoResultDialog> createState() => _NoResultDialogState();
}

class _NoResultDialogState extends State<_NoResultDialog> {
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final points = widget.points;
    return AlertDialog(
      title: const Text('Mark as no result?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('The match is called off (rain, bad light, ...). Each team gets '
                '$points point${points == 1 ? '' : 's'}. It does not count for net run rate.'),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              controller: _reason,
              decoration: const InputDecoration(labelText: 'Reason (optional)', hintText: 'Rain'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.pop(context, _reason.text),
          child: const Text('Save no result'),
        ),
      ],
    );
  }
}

/// Picks who is given the win and an optional reason; pops both, or null on cancel.
class _WalkoverDialog extends StatefulWidget {
  final String nameA;
  final String nameB;
  final int points;
  final bool knockout;

  const _WalkoverDialog({
    required this.nameA,
    required this.nameB,
    required this.points,
    required this.knockout,
  });

  @override
  State<_WalkoverDialog> createState() => _WalkoverDialogState();
}

class _WalkoverDialogState extends State<_WalkoverDialog> {
  final _reason = TextEditingController();
  String? _winner;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Walkover'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Who is given the win? (The other team did not play.)'),
            RadioGroup<String>(
              groupValue: _winner,
              onChanged: (v) => setState(() => _winner = v),
              child: Column(
                children: [
                  RadioListTile<String>(
                    contentPadding: EdgeInsets.zero,
                    title: Text(widget.nameA),
                    value: 'A',
                  ),
                  RadioListTile<String>(
                    contentPadding: EdgeInsets.zero,
                    title: Text(widget.nameB),
                    value: 'B',
                  ),
                ],
              ),
            ),
            Text('The winner gets ${widget.points} points (the other team 0). It does not count for net run rate.'
                '${widget.knockout ? ' The winner moves to the next round.' : ''}'),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              controller: _reason,
              decoration: const InputDecoration(labelText: 'Reason (optional)', hintText: 'Did not turn up'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: _winner == null
              ? null
              : () => Navigator.pop(context, (winner: _winner!, reason: _reason.text)),
          child: const Text('Save walkover'),
        ),
      ],
    );
  }
}
