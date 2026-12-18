import 'package:csv/csv.dart';

import '../../models/match.dart';
import '../cricket/knockout_series.dart';
import '../constants.dart';

/// A cell that starts with `=`, `+`, `-` or `@` is run as a formula by
/// spreadsheet apps (CSV/formula injection), and team names and labels are
/// typed by people — so such a cell gets a leading apostrophe, which
/// spreadsheets show as plain text.
String csvSafe(String value) {
  if (value.isEmpty) return value;
  return '=+-@'.contains(value[0]) ? "'$value" : value;
}

/// Builds one CSV covering every stage (league, knockout, tie-breaker) for a
/// sport — "round 1, round 2, everything" in one downloadable file, sorted
/// so a category's league matches come before its knockout matches.
String buildMatchesCsv(List<Match> matches) {
  final sorted = List<Match>.of(matches)
    ..sort((a, b) {
      final byCategory = a.category.compareTo(b.category);
      if (byCategory != 0) return byCategory;
      final byStage = a.stage.index.compareTo(b.stage.index);
      if (byStage != 0) return byStage;
      return a.matchNumber.compareTo(b.matchNumber);
    });

  final rows = <List<dynamic>>[
    [
      'Category',
      'Stage',
      'Match Code',
      'Label',
      'Team A',
      'Team B',
      'Score A',
      'Score B',
      'Winner',
      'Status',
      'Venue',
      'Court',
    ],
    for (final m in sorted)
      [
        categoryLabel(m.category),
        m.stage.name,
        m.matchCode,
        csvSafe(m.label),
        csvSafe(m.teamA.name ?? 'TBD'),
        csvSafe(m.teamB.name ?? 'TBD'),
        m.scoreA ?? '',
        m.scoreB ?? '',
        if (m.resultType == ResultType.noResult)
          'No result'
        else
          switch (m.result) {
            MatchResult.teamA => csvSafe(m.teamA.name ?? 'Team A'),
            MatchResult.teamB => csvSafe(m.teamB.name ?? 'Team B'),
            MatchResult.tie => 'Tie',
            null => '',
          },
        isGameVoid(m) ? 'not needed' : m.status.name,
        csvSafe(m.venue ?? ''),
        csvSafe(m.court ?? ''),
      ],
  ];

  return const ListToCsvConverter().convert(rows);
}
