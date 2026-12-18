import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../core/constants.dart';
import '../core/design/app_colors.dart';
import '../core/design/app_radius.dart';
import '../core/design/app_spacing.dart';
import '../core/cricket/knockout_series.dart';
import '../models/match.dart';
import 'status_badge.dart';

/// A simple knockout bracket visual. Renders whichever shape is actually
/// present (see core/utils/bracket_resolver.dart's 2/3/4-team generators —
/// the admin picks the qualifier count, so this needs to handle all three):
/// just a Final (2 teams), Semifinal + Final (3 teams, Seed 1 had a bye), or
/// the full Match 1/2/3 + Final (4 teams). Not a package dependency — a
/// custom widget is simpler than pulling in a generic tree-drawing library
/// for these few fixed shapes.
class BracketTree extends StatelessWidget {
  final List<Match> knockoutMatches; // KO1, KO2, KO3, KOF — whichever exist
  final void Function(Match match)? onTapMatch;

  const BracketTree({super.key, required this.knockoutMatches, this.onTapMatch});

  /// Cricket names where an empty slot comes from ("Winner of SF1"); badminton's
  /// bracket keeps its original plain "TBD".
  bool get _namesSources => knockoutMatches.any((m) => m.sport == Sport.cricket);

  Match? _byCode(String code) {
    for (final m in knockoutMatches) {
      if (m.matchCode == code) return m;
    }
    return null;
  }

  /// True when the bracket has a round [code] — one match, or a series.
  bool _has(String code) =>
      knockoutMatches.any((m) => m.matchCode == code || m.seriesCode == code);

  bool _isSeries(String code) => knockoutMatches.any((m) => m.seriesCode == code);

  /// One round of the bracket: a single match box, or — when the round is a
  /// Best of 3 / 5 — a block with the running score and one box per game.
  Widget _roundBox(
    BuildContext context,
    String code, {
    String? subtitle,
    bool highlight = false,
    bool fromSources = false,
  }) {
    final games = gamesOfSeries(code, knockoutMatches);
    if (games.isEmpty) {
      final m = _byCode(code);
      if (m == null) return const SizedBox.shrink();
      return _BracketBox(
          match: m, onTap: onTapMatch, subtitle: subtitle, highlight: highlight, fromSources: fromSources);
    }
    final status = seriesStatus(games);
    final title = games.first.label.replaceFirst(RegExp(r' — Game \d+.*$'), '');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '$title — ${seriesLabel(status.bestOf)} (${status.scoreText})',
          style: Theme.of(context).textTheme.titleSmall,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: AppSpacing.xs),
        if (subtitle != null) ...[
          Text(subtitle, style: Theme.of(context).textTheme.bodySmall, textAlign: TextAlign.center),
          const SizedBox(height: AppSpacing.xs),
        ],
        for (var i = 0; i < games.length; i++) ...[
          _BracketBox(
              match: games[i],
              onTap: onTapMatch,
              highlight: highlight,
              fromSources: fromSources,
              title: 'Game ${games[i].seriesGame ?? i + 1}'),
          if (i < games.length - 1) const SizedBox(height: AppSpacing.xs),
        ],
      ],
    );
  }

  /// Renders the Final slot — a single box normally, or (when the admin
  /// picked a best-of-3 Final — see bracket_resolver.dart's _finalGames)
  /// a stack of game boxes with a running series score. teamA/teamB are
  /// identical across KOF1/KOF2[/KOF3] by construction, so any one game's
  /// refs name the two sides consistently for the series-score label.
  Widget _finalSlot(BuildContext context, {Match? koF1, Match? koF2, Match? koF3, String? subtitle}) {
    if (koF1 == null) return const SizedBox.shrink();
    final games = [koF1, koF2!, ?koF3];
    final aWins = games.where((m) => m.hasFinalResult && m.result == MatchResult.teamA).length;
    final bWins = games.where((m) => m.hasFinalResult && m.result == MatchResult.teamB).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Final — Best of 3 ($aWins–$bWins)',
          style: Theme.of(context).textTheme.titleSmall,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: AppSpacing.xs),
        if (subtitle != null) ...[
          Text(subtitle, style: Theme.of(context).textTheme.bodySmall, textAlign: TextAlign.center),
          const SizedBox(height: AppSpacing.xs),
        ],
        for (var i = 0; i < games.length; i++) ...[
          _BracketBox(match: games[i], onTap: onTapMatch, highlight: true),
          if (i < games.length - 1) const SizedBox(height: AppSpacing.xs),
        ],
      ],
    );
  }

  /// 5-16 team knockouts (codes R16_n / QFn / SFn): drawn round by round, top
  /// to bottom, since there are too many boxes for the fixed 2/3/4 shapes.
  bool get _isRoundBased => knockoutMatches.any((m) =>
      m.matchCode.startsWith('R16_') || m.matchCode.startsWith('QF') || m.matchCode.startsWith('SF'));

  Widget _roundBased(BuildContext context) {
    final rounds = <(String, String)>[
      ('R16_', 'Round of 16'),
      ('QF', 'Quarterfinals'),
      ('SF', 'Semifinals'),
    ];
    final textTheme = Theme.of(context).textTheme;
    // A round is a match code, or the series code its games share.
    String roundOf(Match m) => m.seriesCode ?? m.matchCode;
    // The first round actually played; a team already named in a later match
    // (its slot came from a seed, not a winner) skipped it with a bye.
    final firstPrefix = [
      for (final (prefix, _) in rounds)
        if (knockoutMatches.any((m) => m.matchCode.startsWith(prefix))) prefix,
    ].first;
    final byes = <int, String>{};
    for (final m in knockoutMatches) {
      if (m.matchCode.startsWith(firstPrefix)) continue;
      for (final (source, team) in [(m.teamASource, m.teamA), (m.teamBSource, m.teamB)]) {
        if (source?.type == 'seed' && team.name != null) byes[source!.seed!] = team.name!;
      }
    }
    final byeNames = (byes.entries.toList()..sort((a, b) => a.key.compareTo(b.key)))
        .map((e) => e.value)
        .toList();
    final sections = <Widget>[];
    var firstRound = true;
    for (final (prefix, title) in rounds) {
      final ms = knockoutMatches.where((m) => m.matchCode.startsWith(prefix)).toList()
        ..sort((a, b) => a.matchNumber.compareTo(b.matchNumber));
      if (ms.isEmpty) continue;
      final codes = <String>[];
      for (final m in ms) {
        if (!codes.contains(roundOf(m))) codes.add(roundOf(m));
      }
      sections.add(Padding(
        padding: const EdgeInsets.only(top: AppSpacing.sm, bottom: AppSpacing.xs),
        child: Text(title, style: textTheme.titleMedium),
      ));
      if (firstRound && byeNames.isNotEmpty) {
        sections.add(Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.xs),
          child: Text('Bye (skip this round): ${byeNames.join(', ')}', style: textTheme.bodySmall),
        ));
      }
      firstRound = false;
      for (final code in codes) {
        sections.add(Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.sm),
          child: _roundBox(context, code, fromSources: true),
        ));
      }
      sections.add(Icon(Icons.arrow_downward_rounded, color: Theme.of(context).colorScheme.outline));
    }
    final koF1 = _byCode('KOF1');
    sections.add(Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xs),
      child: koF1 != null
          ? _finalSlot(context, koF1: koF1, koF2: _byCode('KOF2'), koF3: _byCode('KOF3'))
          : _roundBox(context, 'KOF', highlight: true, fromSources: true),
    ));
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: sections),
    ).animate().fadeIn(duration: 250.ms);
  }

  @override
  Widget build(BuildContext context) {
    final hasKo1 = _has('KO1');
    final hasKo2 = _has('KO2');
    final hasKo3 = _has('KO3');
    final koF1 = _byCode('KOF1'); // badminton's older Best-of-3 Final
    final koF2 = _byCode('KOF2');
    final koF3 = _byCode('KOF3');
    final hasFinal = _has('KOF') || koF1 != null;

    if (!hasFinal) {
      return Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          children: [
            Icon(Icons.account_tree_outlined, size: 40, color: Theme.of(context).colorScheme.outline),
            const SizedBox(height: AppSpacing.sm),
            const Text('Bracket not generated yet — check back once the league stage wraps up.'),
          ],
        ),
      );
    }

    if (_isRoundBased) return _roundBased(context);

    final arrow = Icon(Icons.arrow_downward_rounded, color: Theme.of(context).colorScheme.outline);

    Widget finalBox({String? subtitle}) {
      if (koF1 != null) {
        return _finalSlot(context, koF1: koF1, koF2: koF2, koF3: koF3, subtitle: subtitle);
      }
      return _roundBox(context, 'KOF',
          subtitle: subtitle, highlight: true, fromSources: _namesSources);
    }

    // 2-team shape: just the Final.
    if (!hasKo1) {
      return Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: finalBox(),
      ).animate().fadeIn(duration: 250.ms);
    }

    // 3-team shape: Semifinal (Seeds 2 vs 3) -> Final (Seed 1 had a bye).
    if (!hasKo2 || !hasKo3) {
      return Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _roundBox(context, 'KO1', subtitle: 'Winner faces Seed 1 (bye) in the Final'),
            const SizedBox(height: AppSpacing.xs),
            arrow,
            const SizedBox(height: AppSpacing.xs),
            finalBox(subtitle: 'Seed 1 (bye) vs the Semifinal winner'),
          ],
        ),
      ).animate().fadeIn(duration: 250.ms);
    }

    // 4-team shape (the original, unchanged).
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Two single matches sit side by side; a series needs the full width
          // to show its games, so those stack.
          if (_isSeries('KO1') || _isSeries('KO2')) ...[
            _roundBox(context, 'KO1'),
            const SizedBox(height: AppSpacing.sm),
            _roundBox(context, 'KO2'),
          ] else
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _roundBox(context, 'KO1')),
                const SizedBox(width: AppSpacing.sm),
                Expanded(child: _roundBox(context, 'KO2')),
              ],
            ),
          const SizedBox(height: AppSpacing.xs),
          arrow,
          const SizedBox(height: AppSpacing.xs),
          _roundBox(context, 'KO3',
              subtitle: 'Loser of SF1 vs Winner of SF2 — winner reaches the Final', fromSources: _namesSources),
          const SizedBox(height: AppSpacing.xs),
          arrow,
          const SizedBox(height: AppSpacing.xs),
          finalBox(subtitle: 'Winner of SF1 vs Winner of the Final Qualifier'),
        ],
      ),
    ).animate().fadeIn(duration: 250.ms);
  }
}

class _BracketBox extends StatelessWidget {
  final Match match;
  final void Function(Match match)? onTap;
  final String? subtitle;
  final bool highlight;

  /// Show "Winner of QF1" instead of "TBD" for a slot that isn't decided yet.
  final bool fromSources;

  /// Replaces the match's own label (a series block already shows the round's name).
  final String? title;

  const _BracketBox(
      {required this.match,
      this.onTap,
      this.subtitle,
      this.highlight = false,
      this.fromSources = false,
      this.title});

  String _name(TeamRef team, MatchSource? source) {
    if (team.name != null) return team.name!;
    if (fromSources && source?.matchCode != null) {
      const fixedShape = {'KO1': 'SF1', 'KO2': 'SF2', 'KO3': 'Qualifier'};
      final code = source!.matchCode!;
      return '${source.type == 'loser' ? 'Loser' : 'Winner'} of ${fixedShape[code] ?? code.replaceAll('_', ' ')}';
    }
    return 'TBD';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final card = Card(
      color: highlight ? scheme.primary.withValues(alpha: 0.1) : null,
      shape: highlight
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.md),
              side: BorderSide(color: scheme.primary.withValues(alpha: 0.4)),
            )
          : null,
      child: InkWell(
        onTap: onTap == null ? null : () => onTap!(match),
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.sm + 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title ?? match.label,
                      style: Theme.of(context).textTheme.labelLarge,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  StatusBadge(status: match.status, notNeeded: isGameVoid(match)),
                ],
              ),
              const SizedBox(height: AppSpacing.xs + 2),
              _TeamLine(name: _name(match.teamA, match.teamASource), won: match.result == MatchResult.teamA),
              _TeamLine(name: _name(match.teamB, match.teamBSource), won: match.result == MatchResult.teamB),
              if (subtitle != null) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(subtitle!, style: Theme.of(context).textTheme.bodySmall),
              ],
            ],
          ),
        ),
      ),
    );
    // A game nobody needs any more (its series is already won) is dimmed.
    return isGameVoid(match) ? Opacity(opacity: 0.5, child: card) : card;
  }
}

class _TeamLine extends StatelessWidget {
  final String name;
  final bool won;

  const _TeamLine({required this.name, required this.won});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        if (won) ...[
          Icon(Icons.emoji_events_rounded, size: 13, color: AppColors.winGreen),
          const SizedBox(width: 4),
        ],
        Expanded(
          child: Text(
            name,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: won ? FontWeight.w800 : FontWeight.w400,
              color: won ? scheme.onSurface : scheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}
