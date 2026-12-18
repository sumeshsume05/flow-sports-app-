import '../../models/match.dart';
import '../cricket/knockout_series.dart';

/// Final placement for a completed knockout bracket, whatever its shape
/// (2/3/4 teams — see bracket_resolver.dart — or a 5-16 team knockout whose
/// Semifinals are SF1/SF2). [semifinalists] is the teams
/// who reached the knockout stage but never the Final — 2 of them for the
/// 4-team shape, 1 for the 3-team shape (Seed 1 had a bye), none for the
/// 2-team shape (just a Final, nobody else to show).
class Podium {
  final TeamRef champion;
  final TeamRef runnerUp;
  final List<TeamRef> semifinalists;

  Podium({required this.champion, required this.runnerUp, required this.semifinalists});
}

/// Derives final placement from whichever knockout bracket shape is
/// actually present (see bracket_resolver.dart's 2/3/4-team generators) —
/// 1st/2nd normally come straight from the Final (KOF), or from a best-of-3
/// series (KOF1/KOF2[/KOF3] — see bracket_resolver.dart's _finalGames and
/// generateFinalGame3) when the admin picked that format instead. Who counts
/// as a "semifinalist" (shown as 3rd place) depends on the qualifier shape,
/// independently of the Final format:
///   - 4-team (KO1/KO2/KO3 all present): semifinalists = KO3 loser + KO2
///     loser (the two teams who never reached the Final) — unchanged from
///     the original fixed shape.
///   - 3-team (KO1 present, no KO2/KO3): semifinalists = [KO1 loser] (the
///     one team eliminated in the Semifinal; Seed 1 had a bye).
///   - 2-team (neither KO1 nor KO2/KO3): semifinalists = [] — there's no
///     3rd place to show when only 2 teams qualified at all.
/// Returns null until every match that actually exists in the shape has a
/// genuine (non-tied) result — same reasoning as resolveDependentSlots in
/// bracket_resolver.dart: a tied score can't legitimately happen in a
/// completed badminton game, so treating one as "not team A, so team B
/// must have won" would silently show the wrong podium instead of the
/// honest "not decided yet" state.
Podium? computePodium(List<Match> knockoutMatches) {
  Match? byCode(String code) {
    for (final m in knockoutMatches) {
      if (m.matchCode == code) return m;
    }
    return null;
  }

  // Each round is one match or (cricket) a Best of 3 / 5 series — either way
  // the outcome says who won it and who lost it.
  KnockoutOutcome outcome(String code) => knockoutOutcome(code, knockoutMatches);

  // Badminton's older best-of-3 Final: KOF1/KOF2[/KOF3], not stored as a series.
  final kof1 = byCode('KOF1');
  final kof2 = byCode('KOF2');
  final kof3 = byCode('KOF3');
  bool decided(Match? m) => m != null && m.hasFinalResult && m.result != MatchResult.tie;

  TeamRef winnerOf(Match m) => m.result == MatchResult.teamA ? m.teamA : m.teamB;
  TeamRef loserOf(Match m) => m.result == MatchResult.teamA ? m.teamB : m.teamA;

  TeamRef champion;
  TeamRef runnerUp;
  final finalRound = outcome('KOF');
  if (finalRound.exists) {
    // Single Final, or a Final played as a series.
    if (!finalRound.decided) return null;
    champion = finalRound.winner!;
    runnerUp = finalRound.loser!;
  } else if (kof1 != null) {
    // Best-of-3 Final: whoever wins 2 of the (up to 3) games is champion.
    // teamA/teamB are identical across all games in the series (shared
    // teamASource/teamBSource at generation time), so either game's refs
    // name the two sides consistently.
    if (!decided(kof1) || !decided(kof2)) return null;
    final aWins = [kof1, kof2!].where((m) => m.result == MatchResult.teamA).length;
    final bWins = [kof1, kof2].where((m) => m.result == MatchResult.teamB).length;
    if (aWins == 2) {
      champion = kof1.teamA;
      runnerUp = kof1.teamB;
    } else if (bWins == 2) {
      champion = kof1.teamB;
      runnerUp = kof1.teamA;
    } else {
      // Split 1-1 — needs the decider (Game 3).
      if (!decided(kof3)) return null;
      champion = winnerOf(kof3!);
      runnerUp = loserOf(kof3);
    }
  } else {
    return null;
  }

  final sf1 = outcome('SF1');
  final sf2 = outcome('SF2');
  final ko1 = outcome('KO1');
  final ko2 = outcome('KO2');
  final ko3 = outcome('KO3');
  final List<TeamRef> semifinalists;
  if (sf1.exists && sf2.exists) {
    // Bigger knockout (5-16 teams): the two Semifinal losers.
    if (!sf1.decided || !sf2.decided) return null;
    semifinalists = [sf1.loser!, sf2.loser!];
  } else if (ko2.exists && ko3.exists) {
    // 4-team shape.
    if (!ko3.decided || !ko2.decided) return null;
    semifinalists = [ko3.loser!, ko2.loser!];
  } else if (ko1.exists) {
    // 3-team shape — Seed 1 had a bye, so only KO1's loser is a "3rd place".
    if (!ko1.decided) return null;
    semifinalists = [ko1.loser!];
  } else {
    // 2-team shape — nobody else to show.
    semifinalists = const [];
  }

  return Podium(
    champion: champion,
    runnerUp: runnerUp,
    semifinalists: semifinalists,
  );
}
