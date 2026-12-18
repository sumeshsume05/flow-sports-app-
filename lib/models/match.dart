import 'package:cloud_firestore/cloud_firestore.dart';

import '../core/cricket/cricket_rules.dart';
import '../core/cricket/match_scoring.dart';
import '../core/cricket/cricket_toss.dart';

/// [friendly] matches are practice/exhibition games: shown in match lists but
/// never counted in standings, qualification or the bracket (every one of
/// those filters on `league`/`knockout`/`tiebreaker` by name, so a friendly
/// is excluded by default).
enum MatchStage { league, knockout, tiebreaker, friendly }

enum MatchStatus { upcoming, live, completed }

enum MatchResult { teamA, teamB, tie }

/// Values of [Match.resultType] (cricket): how a match ended when it wasn't
/// simply played to a result.
class ResultType {
  static const noResult = 'noResult';
  static const walkover = 'walkover';
}

MatchStage stageFromString(String s) =>
    MatchStage.values.firstWhere((e) => e.name == s, orElse: () => MatchStage.league);

MatchStatus statusFromString(String s) => MatchStatus.values
    .firstWhere((e) => e.name == s, orElse: () => MatchStatus.upcoming);

MatchResult? resultFromString(String? s) {
  if (s == null) return null;
  return MatchResult.values.firstWhere((e) => e.name == s);
}

/// A resolved-or-TBD reference to one side of a match.
class TeamRef {
  final String? teamId;
  final String? name;

  const TeamRef({this.teamId, this.name});

  bool get isTbd => teamId == null;

  static const TeamRef tbd = TeamRef();

  factory TeamRef.fromMap(Map<String, dynamic>? map) {
    if (map == null) return TeamRef.tbd;
    return TeamRef(teamId: map['teamId'] as String?, name: map['name'] as String?);
  }

  Map<String, dynamic> toMap() => {'teamId': teamId, 'name': name};
}

/// Describes how a knockout slot should be auto-filled once its dependency resolves.
/// type is one of: "seed", "winner", "loser".
class MatchSource {
  final String type;
  final int? seed;
  final String? matchCode;

  const MatchSource.seed(this.seed)
      : type = 'seed',
        matchCode = null;

  const MatchSource.winnerOf(this.matchCode)
      : type = 'winner',
        seed = null;

  const MatchSource.loserOf(this.matchCode)
      : type = 'loser',
        seed = null;

  const MatchSource._raw(this.type, this.seed, this.matchCode);

  static MatchSource? fromMap(Map<String, dynamic>? map) {
    if (map == null) return null;
    return MatchSource._raw(
      map['type'] as String,
      map['seed'] as int?,
      map['matchCode'] as String?,
    );
  }

  Map<String, dynamic> toMap() => {'type': type, 'seed': seed, 'matchCode': matchCode};
}

/// Reads a viewer-writable counter map defensively: anyone can write to
/// `reactionCounts` / `predictionCounts`, so a non-integer value must never be
/// able to crash every screen that streams matches. Bad entries read as 0.
/// Public so it can be tested.
Map<String, int> parseCountMap(Object? raw) {
  if (raw is! Map) return const {};
  return {for (final e in raw.entries) '${e.key}': e.value is int ? e.value as int : 0};
}

class Match {
  final String id;
  final String sport;
  final String category;
  final String season;
  final MatchStage stage;
  final int matchNumber;
  final String label;
  final String matchCode;

  /// Which league section this match belongs to (e.g. 'A', 'B'), or null for
  /// a non-sectioned category or any non-league-stage match. See
  /// round_robin.generateSectionedLeagueMatches.
  final String? section;

  final TeamRef teamA;
  final TeamRef teamB;
  final MatchSource? teamASource;
  final MatchSource? teamBSource;

  final int? scoreA;
  final int? scoreB;
  final MatchResult? result;

  final MatchStatus status;

  final DateTime? scheduledAt;
  final String? venue;
  final String? court;
  final String? notes;

  final String notifyTopic;

  /// Viewer reaction tap counts, keyed by [ReactionEmoji] key. Absent on
  /// docs written before this feature, hence the empty-map default.
  final Map<String, int> reactionCounts;

  /// Denormalized copy of the latest `commentary` subcollection entry's
  /// text/time, written alongside it in the same batch (see
  /// `FirestoreService.postCommentary`) purely so the match list can show a
  /// preview without an extra listener per card. Null until the first entry.
  final String? lastCommentaryText;
  final DateTime? lastCommentaryAt;

  /// Viewer "who wins" prediction tap counts, keyed by [PredictionChoice].
  /// Absent on docs written before this feature, hence the empty-map default.
  final Map<String, int> predictionCounts;

  /// Only set for `stage == tiebreaker` matches: which tie-breaker round this
  /// belongs to (1, 2, ...). A tie-breaker can itself end in another tie
  /// among some or all of its teams, needing a fresh round among just the
  /// still-tied subset — this distinguishes that new round's matches from
  /// the earlier one's, since both can involve overlapping/identical teams.
  final int? tiebreakerRound;

  /// Cricket only. This match's own copy of the rules (stamped from the
  /// tournament default when the match is generated, so a later change to
  /// the default never rewrites a match that already exists), the player ids
  /// picked for each side, and the toss. Absent/empty until set up, and for
  /// every other sport.
  final CricketRules? rules;
  final List<String> lineupA;
  final List<String> lineupB;
  final CricketToss? toss;

  /// Cricket only, written by live scoring. [innings] holds each innings'
  /// openers plus a cached copy of its totals; [summaryText] is the one-line
  /// state for lists ("Team A 45/2 (4.3 ov)"); [live] is who is batting and
  /// bowling right now; [resultText] is "Team B won by 3 wickets".
  final List<InningsRecord> innings;
  final String? summaryText;
  final Map<String, dynamic>? live;
  final String? resultText;

  /// "Arun 12* (8), Gopi 3 (2) · Bowling: Dinesh 1-0-8-1" while live — who is
  /// batting and bowling, for the match card.
  final String? liveText;

  /// 'A' | 'B' when the admin picked the winner of a tied knockout match by
  /// hand instead of playing a super over; null otherwise.
  final String? tieDecision;

  /// Cricket only: 'noResult' (abandoned — both sides share the points) or
  /// 'walkover' (one side didn't play, the other is given the win); null for a
  /// match that was played to a result. A no-result match carries
  /// `result: tie` so it still counts as finished, but the points table reads
  /// this field first.
  final String? resultType;

  /// Cricket only: each player's batting and bowling line for this match,
  /// keyed by player id, written when the match is finished (and cleared if it
  /// is reopened). Feeds the player leaderboards without replaying balls.
  /// Super-over runs and wickets are never in it. Null for a match finished
  /// before this existed, a walkover or a no-result.
  final Map<String, Map<String, int>>? playerStats;

  /// Cricket knockout series (Best of 3 / Best of 5). Every game of a series
  /// is its own match; [seriesCode] is the round's code (e.g. 'SF1') shared by
  /// all of them — later rounds name the *series* as their source, so the
  /// winner moves on only once the series is decided. Null for a single match.
  /// [seriesGame] is this game's number (1-based), [seriesBestOf] the series
  /// length (3 or 5).
  final String? seriesCode;
  final int? seriesGame;
  final int? seriesBestOf;

  /// True once the series is already won and this game is no longer needed.
  /// The game stays `upcoming` (nothing is deleted) but is hidden from play.
  final bool seriesVoid;

  /// True when the admin chose to play a "not needed" game anyway, so it is
  /// never marked not-needed again.
  final bool seriesKeep;

  bool get inSeries => seriesCode != null;

  Match({
    required this.id,
    required this.sport,
    required this.category,
    required this.season,
    required this.stage,
    required this.matchNumber,
    required this.label,
    required this.matchCode,
    this.section,
    required this.teamA,
    required this.teamB,
    this.teamASource,
    this.teamBSource,
    this.scoreA,
    this.scoreB,
    this.result,
    this.status = MatchStatus.upcoming,
    this.scheduledAt,
    this.venue,
    this.court,
    this.notes,
    required this.notifyTopic,
    this.reactionCounts = const {},
    this.lastCommentaryText,
    this.lastCommentaryAt,
    this.predictionCounts = const {},
    this.tiebreakerRound,
    this.rules,
    this.lineupA = const [],
    this.lineupB = const [],
    this.toss,
    this.innings = const [],
    this.summaryText,
    this.live,
    this.resultText,
    this.liveText,
    this.tieDecision,
    this.resultType,
    this.playerStats,
    this.seriesCode,
    this.seriesGame,
    this.seriesBestOf,
    this.seriesVoid = false,
    this.seriesKeep = false,
  });

  factory Match.fromFirestore(DocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data()!;
    return Match(
      id: doc.id,
      sport: data['sport'] as String,
      category: data['category'] as String,
      season: data['season'] as String? ?? '',
      stage: stageFromString(data['stage'] as String),
      matchNumber: data['matchNumber'] as int,
      label: data['label'] as String,
      matchCode: data['matchCode'] as String,
      section: data['section'] as String?,
      teamA: TeamRef.fromMap(data['teamA'] as Map<String, dynamic>?),
      teamB: TeamRef.fromMap(data['teamB'] as Map<String, dynamic>?),
      teamASource: MatchSource.fromMap(data['teamASource'] as Map<String, dynamic>?),
      teamBSource: MatchSource.fromMap(data['teamBSource'] as Map<String, dynamic>?),
      scoreA: data['scoreA'] as int?,
      scoreB: data['scoreB'] as int?,
      result: resultFromString(data['result'] as String?),
      status: statusFromString(data['status'] as String? ?? 'upcoming'),
      scheduledAt: (data['scheduledAt'] as Timestamp?)?.toDate(),
      venue: data['venue'] as String?,
      court: data['court'] as String?,
      notes: data['notes'] as String?,
      notifyTopic: data['notifyTopic'] as String? ?? '',
      reactionCounts: parseCountMap(data['reactionCounts']),
      lastCommentaryText: data['lastCommentaryText'] as String?,
      lastCommentaryAt: (data['lastCommentaryAt'] as Timestamp?)?.toDate(),
      predictionCounts: parseCountMap(data['predictionCounts']),
      tiebreakerRound: data['tiebreakerRound'] as int?,
      rules: data['rules'] is Map
          ? CricketRules.fromMap(Map<String, dynamic>.from(data['rules'] as Map))
          : null,
      lineupA: (data['lineupA'] as List?)?.cast<String>() ?? const [],
      lineupB: (data['lineupB'] as List?)?.cast<String>() ?? const [],
      toss: data['toss'] is Map
          ? CricketToss.fromMap(Map<String, dynamic>.from(data['toss'] as Map))
          : null,
      innings: [
        for (final i in (data['innings'] as List?) ?? const [])
          if (i is Map) InningsRecord.fromMap(Map<String, dynamic>.from(i)),
      ],
      summaryText: data['summaryText'] as String?,
      live: data['live'] is Map ? Map<String, dynamic>.from(data['live'] as Map) : null,
      resultText: data['resultText'] as String?,
      liveText: data['liveText'] as String?,
      tieDecision: data['tieDecision'] as String?,
      resultType: data['resultType'] as String?,
      playerStats: _parsePlayerStats(data['playerStats']),
      seriesCode: data['seriesCode'] as String?,
      seriesGame: data['seriesGame'] as int?,
      seriesBestOf: data['seriesBestOf'] as int?,
      seriesVoid: data['seriesVoid'] as bool? ?? false,
      seriesKeep: data['seriesKeep'] as bool? ?? false,
    );
  }

  static Map<String, Map<String, int>>? _parsePlayerStats(Object? raw) {
    if (raw is! Map) return null;
    return {
      for (final e in raw.entries)
        if (e.value is Map)
          e.key.toString(): {
            for (final f in (e.value as Map).entries)
              if (f.value is num) f.key.toString(): (f.value as num).toInt(),
          },
    };
  }

  Map<String, dynamic> toFirestore() => {
        'sport': sport,
        'category': category,
        'season': season,
        'stage': stage.name,
        'matchNumber': matchNumber,
        'label': label,
        'matchCode': matchCode,
        'section': section,
        'teamA': teamA.toMap(),
        'teamB': teamB.toMap(),
        'teamASource': teamASource?.toMap(),
        'teamBSource': teamBSource?.toMap(),
        'scoreA': scoreA,
        'scoreB': scoreB,
        'result': result?.name,
        'status': status.name,
        'scheduledAt': scheduledAt == null ? null : Timestamp.fromDate(scheduledAt!),
        'venue': venue,
        'court': court,
        'notes': notes,
        'notifyTopic': notifyTopic,
        'tiebreakerRound': tiebreakerRound,
        // Cricket only: written when the match is created so it keeps these
        // rules even if the tournament default changes later.
        if (rules != null) 'rules': rules!.toMap(),
        // Cricket knockout series only.
        if (seriesCode != null) ...{
          'seriesCode': seriesCode,
          'seriesGame': seriesGame,
          'seriesBestOf': seriesBestOf,
        },
      };

  /// A copy of this match carrying [newRules]. Used to stamp a cricket
  /// match with the rules in force at the moment it is generated.
  Match withRules(CricketRules newRules) => Match(
        id: id,
        sport: sport,
        category: category,
        season: season,
        stage: stage,
        matchNumber: matchNumber,
        label: label,
        matchCode: matchCode,
        section: section,
        teamA: teamA,
        teamB: teamB,
        teamASource: teamASource,
        teamBSource: teamBSource,
        scoreA: scoreA,
        scoreB: scoreB,
        result: result,
        status: status,
        scheduledAt: scheduledAt,
        venue: venue,
        court: court,
        notes: notes,
        notifyTopic: notifyTopic,
        reactionCounts: reactionCounts,
        lastCommentaryText: lastCommentaryText,
        lastCommentaryAt: lastCommentaryAt,
        predictionCounts: predictionCounts,
        tiebreakerRound: tiebreakerRound,
        rules: newRules,
        lineupA: lineupA,
        lineupB: lineupB,
        toss: toss,
        innings: innings,
        summaryText: summaryText,
        live: live,
        resultText: resultText,
        liveText: liveText,
        tieDecision: tieDecision,
        resultType: resultType,
        playerStats: playerStats,
        seriesCode: seriesCode,
        seriesGame: seriesGame,
        seriesBestOf: seriesBestOf,
        seriesVoid: seriesVoid,
        seriesKeep: seriesKeep,
      );

  /// A match counts as played only when it is both marked completed *and*
  /// carries a result. Standings, the podium and the bracket all use this, so
  /// a match that was reset to upcoming/live can never keep counting from a
  /// stale result.
  bool get hasFinalResult => status == MatchStatus.completed && result != null;

  /// Computes the result from scores the moment they're saved, mirroring the
  /// source spreadsheet's Winner formula (tie modeled for fidelity even though
  /// a completed badminton game can't actually finish level).
  static MatchResult? computeResult(int? scoreA, int? scoreB) {
    if (scoreA == null || scoreB == null) return null;
    if (scoreA == scoreB) return MatchResult.tie;
    return scoreA > scoreB ? MatchResult.teamA : MatchResult.teamB;
  }
}
