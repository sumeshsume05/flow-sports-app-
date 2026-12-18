import '../core/cricket/knockout_series.dart';
import '../core/utils/bracket_resolver.dart';
import '../models/match.dart';
import 'firestore_service.dart';

/// Knockout bookkeeping shared by every way a cricket match can finish
/// (scored to a result, walkover): who advances into the next round, and what
/// has to be cleared again when a finished match is reopened.
///
/// A knockout round is either one match or a series (Best of 3 / 5). For a
/// series the *round* decides who advances — one game is never enough unless
/// it settles the series — and each plan also says which games became "not
/// needed" (or needed again) as a result, in [voids] (match id → new flag).

Match _asFinished(Match m, int? scoreA, int? scoreB, MatchResult result) => Match(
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
      scoreA: scoreA,
      scoreB: scoreB,
      result: result,
      status: MatchStatus.completed,
      notifyTopic: m.notifyTopic,
      seriesCode: m.seriesCode,
      seriesGame: m.seriesGame,
      seriesBestOf: m.seriesBestOf,
      seriesKeep: m.seriesKeep,
    );

Match _asReopened(Match m) => Match(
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
      status: MatchStatus.live,
      notifyTopic: m.notifyTopic,
      seriesCode: m.seriesCode,
      seriesGame: m.seriesGame,
      seriesBestOf: m.seriesBestOf,
      seriesKeep: m.seriesKeep,
    );

/// What finishing [m] with a winner would write to the later rounds, or why it
/// can't ([problem] set): a later round already started from the old result.
Future<({String? problem, List<SlotWrite> writes, Map<String, bool> voids})> planKnockoutAdvance(
  FirestoreService service,
  Match m, {
  required int? scoreA,
  required int? scoreB,
  required MatchResult result,
}) async {
  final all = await service.fetchMatches(
    sport: m.sport,
    category: m.category,
    season: m.season,
    stage: 'knockout',
  );
  final completed = _asFinished(m, scoreA, scoreB, result);

  if (m.seriesCode == null) {
    final others = all.where((x) => x.id != m.id).toList();
    final stale = staleDependentUpdates(
      resolveDependentSlots(completed: completed, otherKnockoutMatches: others),
      all,
    );
    if (stale.isNotEmpty) return (problem: _staleMessage(stale), writes: const <SlotWrite>[], voids: const <String, bool>{});
    return (
      problem: null,
      writes: dependentSlotWrites(completed: completed, otherKnockoutMatches: others),
      voids: const <String, bool>{},
    );
  }

  // A series: look at the whole round with this game's new result in it.
  final code = m.seriesCode!;
  final before = gamesOfSeries(code, all);
  final after = [
    for (final g in before)
      if (g.id == m.id) completed else g,
  ];
  final statusBefore = seriesStatus(before);
  final statusAfter = seriesStatus(after);
  final voids = seriesVoidChanges(after);
  final others = all.where((x) => x.seriesCode != code && x.id != m.id).toList();

  if (statusAfter.decided) {
    // The round as one finished match: its two sides and who won.
    final round = Match(
      id: '',
      sport: m.sport,
      category: m.category,
      season: m.season,
      stage: m.stage,
      matchNumber: 0,
      label: m.label,
      matchCode: code,
      teamA: statusAfter.teamA,
      teamB: statusAfter.teamB,
      result: statusAfter.winnerSide == 'A' ? MatchResult.teamA : MatchResult.teamB,
      status: MatchStatus.completed,
      notifyTopic: m.notifyTopic,
    );
    final stale = staleDependentUpdates(
      resolveDependentSlots(completed: round, otherKnockoutMatches: others),
      all,
    );
    if (stale.isNotEmpty) return (problem: _staleMessage(stale), writes: const <SlotWrite>[], voids: const <String, bool>{});
    return (
      problem: null,
      writes: dependentSlotWrites(completed: round, otherKnockoutMatches: others),
      voids: voids,
    );
  }

  if (statusBefore.decided) {
    // A correction took the series back to undecided: whoever it had sent on
    // must come back out of the next round.
    final dependents = dependentsOf(code, others);
    final started = dependents.where(isStarted).toList();
    if (started.isNotEmpty) {
      return (problem: _startedMessage(m.label, started), writes: const <SlotWrite>[], voids: const <String, bool>{});
    }
    return (problem: null, writes: unresolveSlotWrites(code, dependents), voids: voids);
  }

  return (problem: null, writes: const <SlotWrite>[], voids: voids);
}

String _staleMessage(List<Match> stale) =>
    'This changes who advances, but ${stale.map((x) => x.label).join(', ')} already started or was '
    'played. Reset the later round first, then save this result.';

String _startedMessage(String label, List<Match> started) =>
    "Can't reopen $label: ${started.map((x) => x.label).join(', ')} "
    '${started.length == 1 ? 'has' : 'have'} already been started or played from its result. '
    'Reset the later round first, then come back to this match.';

/// What reopening the finished knockout match [m] has to clear in later
/// rounds, or why it can't ([problem] set): a later round was already started.
/// For a series game, later rounds are only affected if reopening takes the
/// series back to undecided.
Future<({String? problem, List<SlotWrite> clears, Map<String, bool> voids})> planKnockoutReopen(
  FirestoreService service,
  Match m,
) async {
  final all = await service.fetchMatches(
    sport: m.sport,
    category: m.category,
    season: m.season,
    stage: 'knockout',
  );

  if (m.seriesCode == null) {
    final dependents = dependentsOf(m.matchCode, all.where((x) => x.id != m.id).toList());
    final started = dependents.where(isStarted).toList();
    if (started.isNotEmpty) {
      return (problem: _startedMessage(m.label, started), clears: const <SlotWrite>[], voids: const <String, bool>{});
    }
    return (problem: null, clears: unresolveSlotWrites(m.matchCode, dependents), voids: const <String, bool>{});
  }

  final code = m.seriesCode!;
  final before = gamesOfSeries(code, all);
  final after = [
    for (final g in before)
      if (g.id == m.id) _asReopened(m) else g,
  ];
  final voids = seriesVoidChanges(after);
  if (!(seriesStatus(before).decided && !seriesStatus(after).decided)) {
    return (problem: null, clears: const <SlotWrite>[], voids: voids);
  }
  final dependents = dependentsOf(code, all.where((x) => x.seriesCode != code).toList());
  final started = dependents.where(isStarted).toList();
  if (started.isNotEmpty) {
    return (problem: _startedMessage(m.label, started), clears: const <SlotWrite>[], voids: const <String, bool>{});
  }
  return (problem: null, clears: unresolveSlotWrites(code, dependents), voids: voids);
}
