import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/design/app_spacing.dart';
import '../../core/utils/delete_warning.dart';
import '../../core/utils/match_grouping.dart';
import '../../models/match.dart';
import '../../services/firestore_service.dart';
import '../../state/auth_state.dart';
import '../../widgets/confirm_dialog.dart';
import '../../widgets/match_card.dart';
import '../../widgets/match_section_header.dart';
import '../../widgets/shimmer_loading.dart';

class AdminMatchListScreen extends StatelessWidget {
  final String sport;
  final String category;
  final String season;
  final _firestoreService = FirestoreService();
  late final _matchesStream =
      _firestoreService.watchMatches(sport: sport, category: category, season: season);

  AdminMatchListScreen({super.key, required this.sport, required this.category, required this.season});

  Future<void> _confirmDelete(BuildContext context, Match match) async {
    final confirmed = await confirmAction(
      context,
      title: 'Delete ${match.label}?',
      message: '${match.teamA.name ?? 'TBD'} vs ${match.teamB.name ?? 'TBD'}. This cannot be undone.',
      bullets: deleteMatchConsequences(match),
      confirmLabel: 'Delete',
      danger: true,
    );
    if (confirmed) {
      try {
        await _firestoreService.deleteMatch(match.id);
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Creating and deleting matches is owner-only; a scorer account only runs
    // the matches that already exist.
    final isOwner = context.watch<AuthState>().isOwner;
    return Scaffold(
      appBar: AppBar(title: const Text('Matches')),
      floatingActionButton: isOwner
          ? FloatingActionButton.extended(
              onPressed: () => context.push('/admin/matches/new?sport=$sport&category=$category'),
              icon: const Icon(Icons.add),
              label: const Text('New match'),
            )
          : null,
      body: StreamBuilder<List<Match>>(
        stream: _matchesStream,
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return const ShimmerList();
          }
          final matches = snapshot.data!;
          if (matches.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: Text(isOwner
                    ? 'No matches yet — generate a schedule from the dashboard first.'
                    : 'No matches yet — the owner has to generate the schedule first.'),
              ),
            );
          }
          final sections = groupMatchesForDisplay(matches);
          return ListView(
            padding: const EdgeInsets.only(bottom: AppSpacing.md),
            children: [
              for (final section in sections) ...[
                MatchSectionHeader(section: section),
                for (final m in section.matches)
                  MatchCard(
                    match: m,
                    onTap: () => context.push('/admin/matches/${m.id}/edit?sport=${m.sport}'),
                    showReactions: false,
                    trailing: isOwner
                        ? IconButton(
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => _confirmDelete(context, m),
                          )
                        : null,
                  ),
              ],
            ],
          );
        },
      ),
    );
  }
}
