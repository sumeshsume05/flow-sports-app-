import 'package:flutter/material.dart';

import '../../core/cricket/player_stats.dart';
import '../../core/design/app_radius.dart';
import '../../core/design/app_spacing.dart';
import '../../models/match.dart';
import '../../models/team.dart';
import '../../services/firestore_service.dart';

/// Player leaderboards for one cricket category: most runs, wickets, fours and
/// sixes. Reads the finished matches once through the same stream the match
/// list uses and adds them up on the phone; names come live from the teams, so
/// a renamed player shows the new name straight away.
class CricketStatsScreen extends StatelessWidget {
  final String sport;
  final String category;
  final String season;

  /// Tests pass one backed by a fake Firestore.
  final FirestoreService? service;

  const CricketStatsScreen({
    super.key,
    required this.sport,
    required this.category,
    required this.season,
    this.service,
  });

  @override
  Widget build(BuildContext context) {
    final fs = service ?? FirestoreService();
    return StreamBuilder<List<Team>>(
      stream: fs.watchTeams(sport: sport, category: category, season: season),
      builder: (context, teamsSnap) => StreamBuilder<List<Match>>(
        stream: fs.watchMatches(sport: sport, category: category, season: season),
        builder: (context, matchesSnap) {
          final ready = teamsSnap.hasData && matchesSnap.hasData;
          return Scaffold(
            appBar: AppBar(title: const Text('Player stats')),
            body: !ready
                ? const Center(child: CircularProgressIndicator())
                : _Boards(teams: teamsSnap.data!, matches: matchesSnap.data!),
          );
        },
      ),
    );
  }
}

class _Boards extends StatelessWidget {
  final List<Team> teams;
  final List<Match> matches;

  const _Boards({required this.teams, required this.matches});

  @override
  Widget build(BuildContext context) {
    final totals = computePlayerTotals(matches).values.toList();
    final names = {
      for (final t in teams)
        for (final p in t.players) p.id: (name: p.name, team: t.name),
    };
    if (totals.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(AppSpacing.lg),
          child: Text(
            'No player stats yet.\nThey appear here as matches finish.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return DefaultTabController(
      length: LeaderboardKind.values.length,
      child: Column(
        children: [
          const TabBar(tabs: [
            Tab(text: 'Runs'),
            Tab(text: 'Wickets'),
            Tab(text: 'Fours'),
            Tab(text: 'Sixes'),
          ]),
          Expanded(
            child: TabBarView(
              children: [
                for (final kind in LeaderboardKind.values)
                  _Board(kind: kind, rows: leaderboard(totals, kind), names: names),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.sm),
            child: Text(
              'Main innings of finished matches only. Super overs, walkovers and '
              'abandoned matches are not counted.',
              style: Theme.of(context).textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }
}

class _Board extends StatelessWidget {
  final LeaderboardKind kind;
  final List<PlayerTotals> rows;
  final Map<String, ({String name, String team})> names;

  const _Board({required this.kind, required this.rows, required this.names});

  String _value(PlayerTotals p) => switch (kind) {
        LeaderboardKind.runs => '${p.runs}',
        LeaderboardKind.wickets => '${p.wickets}',
        LeaderboardKind.fours => '${p.fours}',
        LeaderboardKind.sixes => '${p.sixes}',
      };

  String _detail(PlayerTotals p) => switch (kind) {
        LeaderboardKind.runs =>
          '${p.matches} ${p.matches == 1 ? 'match' : 'matches'} · ${p.balls} balls · SR ${p.strikeRate.toStringAsFixed(1)}',
        LeaderboardKind.wickets =>
          '${p.matches} ${p.matches == 1 ? 'match' : 'matches'} · ${p.bowlBalls ~/ 6}.${p.bowlBalls % 6} overs · Econ ${p.economy.toStringAsFixed(1)}',
        _ => '${p.matches} ${p.matches == 1 ? 'match' : 'matches'} · ${p.runs} runs',
      };

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) {
      return const Center(child: Text('Nobody yet.'));
    }
    final scheme = Theme.of(context).colorScheme;
    return ListView.separated(
      padding: const EdgeInsets.all(AppSpacing.sm + 4),
      itemCount: rows.length,
      separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.xs),
      itemBuilder: (context, i) {
        final p = rows[i];
        final who = names[p.id];
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm + 4, vertical: AppSpacing.sm),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 32,
                child: Text('${i + 1}', style: Theme.of(context).textTheme.titleMedium),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(who?.name ?? 'Unknown player',
                        style: Theme.of(context).textTheme.titleSmall),
                    Text('${who?.team ?? ''}${who == null ? '' : ' · '}${_detail(p)}',
                        style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
              Text(_value(p),
                  key: ValueKey('stat-value-$i'),
                  style: Theme.of(context)
                      .textTheme
                      .headlineSmall
                      ?.copyWith(color: scheme.primary, fontWeight: FontWeight.w700)),
            ],
          ),
        );
      },
    );
  }
}
