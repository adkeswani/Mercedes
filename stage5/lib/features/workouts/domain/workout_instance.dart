import 'package:stage5/core/enums.dart';
import 'package:stage5/features/workouts/domain/climbing.dart';
import 'package:stage5/features/workouts/domain/workout_block.dart';

class WorkoutVersionChanged extends StateError {
  WorkoutVersionChanged()
      : super('This workout was updated before your progress was synced. '
            'Your device draft is preserved, but cannot be applied to the '
            'updated workout.');
}

void verifyWorkoutVersion({
  required Map<String, dynamic> instance,
  String? templateId,
  int? version,
}) {
  if (templateId == null && version == null) return;
  if (templateId == null || version == null) {
    throw ArgumentError('A workout version requires its template ID');
  }
  if (instance['workoutTemplateId'] != templateId ||
      instance['workoutTemplateVersion'] != version) {
    throw WorkoutVersionChanged();
  }
}

Map<String, ExerciseActual> _actualsToSlotMap(List<ExerciseActual> actuals) {
  final result = <String, ExerciseActual>{};
  for (final actual in actuals) {
    if (result.containsKey(actual.slotId)) {
      throw ArgumentError(
        'Exercise actual slot IDs must be unique; '
        '${actual.slotId} is ambiguous',
      );
    }
    result[actual.slotId] = actual;
  }
  return result;
}

/// A specific workout assigned to an athlete on a date.
///
/// Created from a workout template at schedule time. Tracks completion,
/// load metrics, recurrence, and per-exercise actuals. Completed
/// instances are immutable historical records.
class WorkoutInstance {
  WorkoutInstance({
    required this.id,
    required this.programId,
    required this.athleteId,
    required this.workoutTemplateId,
    required this.workoutTemplateVersion,
    required this.scheduledDate,
    required this.assignedBy,
    required this.assignedAt,
    required this.status,
    required this.workoutType,
    required this.createdAt,
    required this.updatedAt,
    this.programVersion = 0,
    this.programEntryId,
    this.programEntrySortOrder,
    this.athleteProgramInstanceId,
    this.programAssignmentId,
    this.relationshipMode,
    this.programOwnerId,
    this.completedAt,
    this.missedAt,
    this.rpe,
    this.durationMinutes,
    this.loadPoints,
    this.loadPointsOverride,
    this.loadPointsOverriddenBy,
    this.loadPointsOverriddenAt,
    this.loadModelVersion = 1,
    this.loadStrategyId,
    this.recurrence,
    this.isRecurrenceRoot = false,
    this.recurrenceRootId,
    Map<String, ExerciseActual>? actualsBySlot,
    List<ExerciseActual>? actuals,
    this.athleteNotes,
  })  : assert(actualsBySlot == null || actuals == null),
        actualsBySlot = actualsBySlot ?? _actualsToSlotMap(actuals ?? const []);

  final String id;
  final String programId;

  /// Owner of the program at assignment time.
  ///
  /// Null only for legacy instances created before this field was introduced.
  final String? programOwnerId;

  /// The published program version this instance was materialized from.
  ///
  /// 0 means the instance was assigned ad-hoc (a single or recurring
  /// workout), not from a program schedule.
  final int programVersion;

  /// Stable source schedule entry identity used for subscription propagation.
  final String? programEntryId;

  /// Latest source ordering, independent of the scheduled date.
  final int? programEntrySortOrder;

  /// First-class athlete-owned program grouping for materialized schedules.
  ///
  /// Legacy documents may only have [programAssignmentId].
  final String? athleteProgramInstanceId;

  /// Groups all instances materialized from a single program assignment.
  ///
  /// Null for ad-hoc assignments. Shared across every instance created by
  /// one `assignProgram` call so the block can be rescheduled or cancelled
  /// together.
  final String? programAssignmentId;

  /// Denormalized relationship mode at materialization time.
  ///
  /// The athlete program instance is authoritative. Null is accepted only for
  /// ad-hoc and legacy workouts.
  final ProgramRelationshipMode? relationshipMode;

  /// Resolves both the first-class reference and its legacy compatibility ID.
  String? get resolvedProgramInstanceId =>
      athleteProgramInstanceId ?? programAssignmentId;

  final String athleteId;
  final String workoutTemplateId;
  final int workoutTemplateVersion;
  final String scheduledDate;
  final String assignedBy;
  final DateTime assignedAt;
  final WorkoutInstanceStatus status;
  final DateTime? completedAt;
  final DateTime? missedAt;
  final int? rpe;
  final int? durationMinutes;
  final double? loadPoints;

  /// Manual load override set by the program owner or athlete.
  ///
  /// When present, takes precedence over the computed [loadPoints]
  /// in dashboard queries and aggregations. The computed value is
  /// preserved so the override can be removed.
  final double? loadPointsOverride;

  /// Who set the load override (userId).
  final String? loadPointsOverriddenBy;

  /// When the load override was set.
  final DateTime? loadPointsOverriddenAt;

  final int loadModelVersion;

  /// Which load strategy produced the computed [loadPoints].
  ///
  /// Null means the default strategy was used. Stored for audit
  /// so historical values remain interpretable.
  final String? loadStrategyId;

  final WorkoutType workoutType;
  final Recurrence? recurrence;
  final bool isRecurrenceRoot;
  final String? recurrenceRootId;
  final Map<String, ExerciseActual> actualsBySlot;

  List<ExerciseActual> get actuals => actualsBySlot.values.toList();
  final String? athleteNotes;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// Whether this instance has been completed by the athlete.
  bool get isCompleted => status == WorkoutInstanceStatus.completed;

  /// Whether this instance was marked as missed.
  bool get isMissed => status == WorkoutInstanceStatus.missed;

  /// Whether this instance is still scheduled (not yet completed or missed).
  bool get isScheduled => status == WorkoutInstanceStatus.scheduled;

  /// The effective load points value for dashboards and aggregations.
  ///
  /// Returns [loadPointsOverride] if the owner has set a manual override,
  /// otherwise returns the computed [loadPoints].
  double? get effectiveLoadPoints => loadPointsOverride ?? loadPoints;

  /// Whether the load points have been manually overridden.
  bool get isLoadOverridden => loadPointsOverride != null;

  /// Validates all required fields and business rules.
  void validate() {
    if (id.isEmpty) {
      throw ArgumentError('id cannot be empty');
    }
    if (programId.isEmpty) {
      throw ArgumentError('programId cannot be empty');
    }
    if (athleteId.isEmpty) {
      throw ArgumentError('athleteId cannot be empty');
    }
    if (workoutTemplateId.isEmpty) {
      throw ArgumentError('workoutTemplateId cannot be empty');
    }
    if (workoutTemplateVersion < 1) {
      throw ArgumentError('workoutTemplateVersion must be >= 1');
    }
    if (scheduledDate.isEmpty) {
      throw ArgumentError('scheduledDate cannot be empty');
    }
    if (assignedBy.isEmpty) {
      throw ArgumentError('assignedBy cannot be empty');
    }
    if (athleteProgramInstanceId != null &&
        programAssignmentId != null &&
        athleteProgramInstanceId != programAssignmentId) {
      throw ArgumentError(
        'athleteProgramInstanceId and programAssignmentId must match',
      );
    }
    if (programEntryId != null &&
        (programEntryId!.isEmpty || programEntryId!.contains('/'))) {
      throw ArgumentError('programEntryId cannot be empty or contain "/"');
    }
    if (programEntrySortOrder != null && programEntrySortOrder! < 0) {
      throw ArgumentError('programEntrySortOrder must be >= 0');
    }

    // ISO 8601 date format validation (YYYY-MM-DD)
    final dateRegex = RegExp(r'^\d{4}-\d{2}-\d{2}$');
    if (!dateRegex.hasMatch(scheduledDate)) {
      throw ArgumentError(
        'scheduledDate must be ISO 8601 date format (YYYY-MM-DD)',
      );
    }

    // RPE validation (1–10, required on completion)
    if (status == WorkoutInstanceStatus.completed) {
      if (rpe == null) {
        throw ArgumentError('rpe is required when status is completed');
      }
      if (durationMinutes == null) {
        throw ArgumentError(
          'durationMinutes is required when status is completed',
        );
      }
      if (completedAt == null) {
        throw ArgumentError('completedAt is required when status is completed');
      }
    }

    if (rpe != null && (rpe! < 1 || rpe! > 10)) {
      throw ArgumentError('rpe must be between 1 and 10');
    }

    if (durationMinutes != null && durationMinutes! < 0) {
      throw ArgumentError('durationMinutes must be >= 0');
    }

    if (loadModelVersion < 1) {
      throw ArgumentError('loadModelVersion must be >= 1');
    }

    // Override audit: if override is set, who and when are required
    if (loadPointsOverride != null) {
      if (loadPointsOverriddenBy == null || loadPointsOverriddenBy!.isEmpty) {
        throw ArgumentError(
          'loadPointsOverriddenBy is required when override is set',
        );
      }
      if (loadPointsOverriddenAt == null) {
        throw ArgumentError(
          'loadPointsOverriddenAt is required when override is set',
        );
      }
    }

    recurrence?.validate();

    for (final entry in actualsBySlot.entries) {
      final actual = entry.value;
      if (entry.key != actual.slotId) {
        throw ArgumentError('Actual result keys must match their slotId');
      }
      actual.validate();
    }
  }
}

/// Per-exercise completion data recorded by the athlete.
///
/// Captures what the athlete actually performed vs. the prescription,
/// including timer data for rest and work duration.
/// Canonical scalar encoding lets Firestore validate every set in one regex,
/// without nested unrolling or additional document lookups.
class ExerciseSetActual {
  const ExerciseSetActual({required this.reps, required this.weight});
  final int reps;
  final int weight;

  void validate() {
    if (reps < 0 ||
        reps > 999999999999999 ||
        weight < 0 ||
        weight > 999999999999999) {
      throw ArgumentError('Set reps and weight must be nonnegative, '
          'using at most 15 digits');
    }
  }

  static String encode(List<ExerciseSetActual> sets) {
    validateSetRowCount(sets.length);
    for (final set in sets) {
      set.validate();
    }
    return sets.map((set) => '${set.reps}:${set.weight}').join('|');
  }

  static List<ExerciseSetActual> decode(Object encoded) {
    if (encoded is! String ||
        RegExp(r'^(?:0|[1-9][0-9]{0,14}):(?:0|[1-9][0-9]{0,14})(?:\|(?:0|[1-9][0-9]{0,14}):(?:0|[1-9][0-9]{0,14})){0,49}$')
                .firstMatch(encoded)
                ?.end !=
            encoded.length) {
      throw const FormatException('Invalid recorded sets');
    }
    return encoded.split('|').map((text) {
      final values = text.split(':');
      return ExerciseSetActual(
          reps: int.parse(values[0]), weight: int.parse(values[1]));
    }).toList();
  }
}

class ExerciseActual {
  ExerciseActual({
    required this.exerciseId,
    required this.mode,
    String? slotId,
    this.sets,
    this.reps,
    this.durationSeconds,
    this.weight,
    this.restSeconds,
    this.attempts,
    this.sent,
    this.roundsCompleted,
    this.notes,
    this.climbingType,
    this.rpe,
    List<ExerciseSetActual>? setResults,
    List<ClimbingCircuitResultRow>? circuitRows,
    List<FreeClimbingResultRow>? freeRows,
  })  : setResults = setResults == null ? null : List.unmodifiable(setResults),
        slotId = slotId ?? 'legacy-result-$exerciseId',
        circuitRows =
            circuitRows == null ? null : List.unmodifiable(circuitRows),
        freeRows = freeRows == null ? null : List.unmodifiable(freeRows),
        hasExplicitSlotId = slotId != null;
  final String slotId;
  final bool hasExplicitSlotId;
  final String exerciseId;
  final ExerciseMode mode;
  final int? sets;
  final int? reps;
  final int? durationSeconds;
  final int? weight;
  final int? restSeconds;
  final List<ExerciseSetActual>? setResults;

  String get recordedSetSummary => setResults != null
      ? [
          for (var i = 0; i < setResults!.length; i++)
            'Set ${i + 1}: ${setResults![i].reps} reps / ${setResults![i].weight} lb'
        ].join('\n')
      : 'Recorded together (individual sets were not recorded): '
          '${[
          if (sets != null) '$sets sets',
          if (reps != null) '$reps reps',
          if (weight != null) '$weight lb',
        ].join(' / ')}';

  /// Number of climbing attempts the athlete made on the route.
  final int? attempts;

  /// Whether the athlete sent (successfully completed) the climbing route.
  final bool? sent;

  /// Rounds (whole laps through an AMRAP block's slots) the athlete
  /// completed within the block's time cap.
  final int? roundsCompleted;
  final String? notes;
  final String? climbingType;
  final int? rpe;
  final List<ClimbingCircuitResultRow>? circuitRows;
  final List<FreeClimbingResultRow>? freeRows;

  Map<String, dynamic> toMap() {
    if (climbingType != null || setResults != null) validate();
    return {
      'exerciseId': exerciseId,
      'mode': mode.name,
      if (climbingType == null) ...{
        'sets': sets,
        'reps': reps,
        'durationSeconds': durationSeconds,
        'weight': weight,
        'restSeconds': restSeconds,
        'attempts': attempts,
        'sent': sent,
        'roundsCompleted': roundsCompleted,
        if (setResults != null)
          'setResults': ExerciseSetActual.encode(setResults!),
      },
      'notes': notes,
      if (climbingType != null) ...{
        'climbingType': climbingType,
        'rpe': rpe,
        'rowIds': [
          for (final row in circuitRows ?? <ClimbingCircuitResultRow>[])
            row.rowId,
          for (final row in freeRows ?? <FreeClimbingResultRow>[]) row.rowId,
        ],
        if (circuitRows != null)
          'circuitRows': circuitRows!.length > maxClimbingRows
              ? encodeCircuitResults(circuitRows!)
              : circuitRows!.map((r) => r.toMap()).toList(),
        if (freeRows != null)
          'freeRows': freeRows!.map((r) => r.toMap()).toList(),
      },
    };
  }

  factory ExerciseActual.fromMap(Map<String, dynamic> data,
      {required String slotId}) {
    final actual = ExerciseActual(
      slotId: slotId,
      exerciseId: data['exerciseId'] as String,
      mode: ExerciseMode.values.byName(data['mode'] as String),
      sets: data['sets'] as int?,
      reps: data['reps'] as int?,
      durationSeconds: data['durationSeconds'] as int?,
      weight: data['weight'] as int?,
      restSeconds: data['restSeconds'] as int?,
      attempts: data['attempts'] as int?,
      sent: data['sent'] as bool?,
      roundsCompleted: data['roundsCompleted'] as int?,
      notes: data['notes'] as String?,
      climbingType: data['climbingType'] as String?,
      rpe: data['rpe'] as int?,
      setResults: data['setResults'] == null
          ? null
          : ExerciseSetActual.decode(data['setResults']!),
      circuitRows: data['circuitRows'] == null
          ? null
          : decodeCircuitResults(data['circuitRows'] as List, data['rowIds']),
      freeRows: (data['freeRows'] as List?)
          ?.map((r) => FreeClimbingResultRow.fromMap(
              Map<String, dynamic>.from(r as Map)))
          .toList(),
    );
    actual.validate();
    if (actual.climbingType != null) {
      validateClimbingRowManifest(data['rowIds'], [
        for (final row in actual.circuitRows ?? <ClimbingCircuitResultRow>[])
          row.rowId,
        for (final row in actual.freeRows ?? <FreeClimbingResultRow>[])
          row.rowId,
      ]);
    }
    return actual;
  }

  void validateForBlock(WorkoutBlock block, {ExerciseSlot? slot}) {
    validate();
    final pinned = slot ?? block.slots.first;
    if (mode != pinned.mode) {
      throw ArgumentError('Actual mode must match its pinned exercise slot');
    }
    if (recordsRepsAndWeight(block, pinned) &&
        setResults == null &&
        (reps == null || weight == null)) {
      throw ArgumentError(
          'Enter reps and weight (lb) for ${pinned.exerciseName ?? pinned.exerciseId}');
    }
    if (setResults != null && !recordsRepsAndWeight(block, pinned)) {
      throw ArgumentError('Recorded sets require a strength/reps activity');
    }
    if (block is ClimbingCircuitBlock) {
      if (climbingType != 'climbingCircuit' ||
          circuitRows == null ||
          circuitRows!.length != block.rows.length) {
        throw ArgumentError(
            'Record completion for every prescribed climbing row');
      }
      for (var i = 0; i < block.rows.length; i++) {
        if (circuitRows![i].rowId != block.rows[i].rowId) {
          throw ArgumentError(
              'Circuit result IDs must match the immutable prescription');
        }
      }
    } else if (block is FreeClimbingBlock) {
      if (climbingType != 'freeClimbing' || freeRows == null) {
        throw ArgumentError(
            'Free climbing requires a result; grade rows are optional');
      }
    } else if (climbingType != null ||
        circuitRows != null ||
        freeRows != null ||
        rpe != null) {
      throw ArgumentError(
          'Climbing row results require a climbing circuit or free climbing block');
    }
  }

  /// Validates actual fields.
  void validate() {
    if (slotId.isEmpty) {
      throw ArgumentError('slotId cannot be empty');
    }
    if (slotId.contains('/')) {
      throw ArgumentError('slotId cannot contain "/"');
    }
    if (exerciseId.isEmpty) {
      throw ArgumentError('exerciseId cannot be empty');
    }
    if (setResults != null) {
      validateSetRowCount(setResults!.length);
      if (setResults!.isEmpty ||
          mode != ExerciseMode.reps ||
          climbingType != null ||
          sets != null ||
          reps != null ||
          weight != null ||
          durationSeconds != null ||
          roundsCompleted != null ||
          attempts != null ||
          sent != null) {
        throw ArgumentError(
            'Recorded sets cannot be empty or mix aggregate actuals');
      }
      for (final set in setResults!) {
        set.validate();
      }
    }
    if (sets != null && sets! < 1) {
      throw ArgumentError('sets must be >= 1 when provided');
    }
    if (reps != null && reps! < 0) {
      throw ArgumentError('reps must be >= 0 when provided');
    }
    if (weight != null && weight! < 0) {
      throw ArgumentError('weight must be >= 0 lb when provided');
    }
    if (durationSeconds != null && durationSeconds! < 0) {
      throw ArgumentError('durationSeconds must be >= 0 when provided');
    }
    if (restSeconds != null && restSeconds! < 0) {
      throw ArgumentError('restSeconds must be >= 0 when provided');
    }
    if (attempts != null && attempts! < 0) {
      throw ArgumentError('attempts must be >= 0 when provided');
    }
    if (roundsCompleted != null && roundsCompleted! < 0) {
      throw ArgumentError('roundsCompleted must be >= 0 when provided');
    }
    if (climbingType != null) {
      if (!['climbingCircuit', 'freeClimbing'].contains(climbingType)) {
        throw ArgumentError('Unknown climbing result type');
      }
      if (sets != null ||
          reps != null ||
          durationSeconds != null ||
          weight != null ||
          restSeconds != null ||
          attempts != null ||
          sent != null ||
          roundsCompleted != null ||
          mode != ExerciseMode.reps) {
        throw ArgumentError('Climbing row results cannot infer other actuals');
      }
      validateClimbingNote(notes);
      validateClimbingRpe(rpe);
      if (climbingType == 'climbingCircuit' &&
          (circuitRows == null ||
              circuitRows!.isEmpty ||
              freeRows != null ||
              rpe != null)) {
        throw ArgumentError(
            'Circuit results require prescribed rows and per-row RPE');
      }
      if (climbingType == 'freeClimbing' &&
          (freeRows == null || circuitRows != null)) {
        throw ArgumentError(
            'Free climbing results cannot contain prescribed rows');
      }
    } else if (rpe != null || circuitRows != null || freeRows != null) {
      throw ArgumentError('Climbing results must identify their type');
    }
    final ids = <String>{};
    if ((circuitRows?.length ?? 0) > maxClimbingCircuitRows) {
      throw ArgumentError(
          'At most $maxClimbingCircuitRows circuit rows are supported');
    }
    for (final row in circuitRows ?? <ClimbingCircuitResultRow>[]) {
      row.validate();
      if (!ids.add(row.rowId))
        throw ArgumentError('Climbing result row IDs must be unique');
    }
    for (final row in freeRows ?? <FreeClimbingResultRow>[]) {
      row.validate();
      if (!ids.add(row.rowId))
        throw ArgumentError('Climbing result row IDs must be unique');
    }
  }
}

/// Recurrence schedule for repeating workout assignments.
///
/// All recurrences are bounded (end date required). Instances are
/// materialized upfront via batch write — no open-ended recurrence.
class Recurrence {
  Recurrence({
    required this.pattern,
    required this.endDate,
    this.daysOfWeek,
    this.intervalDays,
  });
  final RecurrencePattern pattern;
  final List<int>? daysOfWeek;
  final int? intervalDays;
  final String endDate;

  /// Maximum number of instances a single recurrence can generate.
  static const int maxInstances = 364;

  /// Validates recurrence fields.
  void validate() {
    if (endDate.isEmpty) {
      throw ArgumentError('endDate cannot be empty');
    }

    final dateRegex = RegExp(r'^\d{4}-\d{2}-\d{2}$');
    if (!dateRegex.hasMatch(endDate)) {
      throw ArgumentError('endDate must be ISO 8601 date format (YYYY-MM-DD)');
    }

    if (daysOfWeek != null) {
      for (final day in daysOfWeek!) {
        if (day < 1 || day > 7) {
          throw ArgumentError('daysOfWeek values must be 1-7 (Mon-Sun)');
        }
      }
    }

    if (intervalDays != null && intervalDays! < 1) {
      throw ArgumentError('intervalDays must be >= 1 when provided');
    }

    if (pattern == RecurrencePattern.custom && intervalDays == null) {
      throw ArgumentError(
        'intervalDays is required for custom recurrence pattern',
      );
    }
  }

  /// Serializes this recurrence to a Firestore-compatible map.
  Map<String, dynamic> toMap() {
    return {
      'pattern': pattern.name,
      'daysOfWeek': daysOfWeek,
      'intervalDays': intervalDays,
      'endDate': endDate,
    };
  }
}

/// Expands a recurrence pattern into a list of ISO 8601 date strings.
///
/// Pure function — no side effects. The [startDate] is the first date
/// in the series. Returns dates from [startDate] through [endDate]
/// (inclusive) matching the pattern. Capped at [Recurrence.maxInstances].
///
/// For weekly/biweekly: uses [daysOfWeek] (1=Mon..7=Sun). If
/// [daysOfWeek] is null or empty, uses the weekday of [startDate].
/// For custom: advances by [intervalDays] from [startDate].
List<String> expandRecurrence({
  required String startDate,
  required RecurrencePattern pattern,
  required String endDate,
  List<int>? daysOfWeek,
  int? intervalDays,
}) {
  final start = _parseCalendarDate(startDate);
  final end = _parseCalendarDate(endDate);

  if (end.isBefore(start)) return [];

  final dates = <String>[];

  switch (pattern) {
    case RecurrencePattern.weekly:
      _expandWeekly(start, end, daysOfWeek, 1, dates);
    case RecurrencePattern.biweekly:
      _expandWeekly(start, end, daysOfWeek, 2, dates);
    case RecurrencePattern.custom:
      if (intervalDays == null || intervalDays < 1) return [];
      var current = start;
      while (!current.isAfter(end) && dates.length < Recurrence.maxInstances) {
        dates.add(_formatDate(current));
        current = current.add(Duration(days: intervalDays));
      }
  }

  return dates;
}

void _expandWeekly(
  DateTime start,
  DateTime end,
  List<int>? daysOfWeek,
  int weekInterval,
  List<String> dates,
) {
  // Default to start date's weekday if none specified
  final targetDays = (daysOfWeek != null && daysOfWeek.isNotEmpty)
      ? daysOfWeek.toList()
      : [start.weekday];
  targetDays.sort();

  // Find the Monday of the start date's week
  var weekStart = start.subtract(Duration(days: start.weekday - 1));

  while (!weekStart.isAfter(end) && dates.length < Recurrence.maxInstances) {
    for (final day in targetDays) {
      final date = weekStart.add(Duration(days: day - 1));
      if (date.isBefore(start) || date.isAfter(end)) continue;
      dates.add(_formatDate(date));
      if (dates.length >= Recurrence.maxInstances) break;
    }
    weekStart = weekStart.add(Duration(days: 7 * weekInterval));
  }
}

String _formatDate(DateTime date) {
  return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
}

DateTime _parseCalendarDate(String isoDate) {
  final date = DateTime.parse(isoDate);
  // Date-only arithmetic must not gain or lose hours at local clock changes.
  return DateTime.utc(date.year, date.month, date.day);
}

/// Returns [isoDate] (YYYY-MM-DD) advanced by [days] calendar days.
///
/// Used to materialize a program's relative schedule entries against a
/// concrete start date: `scheduledDate = addDays(startDate, dayOffset)`.
String addDays(String isoDate, int days) {
  final date = _parseCalendarDate(isoDate).add(Duration(days: days));
  return _formatDate(date);
}

/// Anchor for translating program day offsets into weekdays.
///
/// 2024-01-01 is a Monday, so program day 0 is treated as a Monday,
/// day 1 a Tuesday, and so on. This lets the program builder reuse the
/// weekday-aware [expandRecurrence] logic against relative day offsets.
const String _offsetAnchorDate = '2024-01-01';

/// Expands a recurrence pattern into a list of program day offsets.
///
/// A program is a relative schedule, so this is the offset-based analogue of
/// [expandRecurrence]: it returns the day offsets (>= 0, measured from
/// program start) that a recurrence generator should fill, starting at
/// [startDayOffset] and continuing for [horizonDays] days (inclusive).
///
/// Program day 0 is treated as a Monday (see [_offsetAnchorDate]), so
/// [daysOfWeek] (1=Mon..7=Sun) selects weekdays within the program's weeks.
/// Capped at [Recurrence.maxInstances].
List<int> expandRecurrenceOffsets({
  required int startDayOffset,
  required RecurrencePattern pattern,
  required int horizonDays,
  List<int>? daysOfWeek,
  int? intervalDays,
}) {
  if (startDayOffset < 0 || horizonDays < 0) return [];

  final startDate = addDays(_offsetAnchorDate, startDayOffset);
  final endDate = addDays(_offsetAnchorDate, startDayOffset + horizonDays);

  final dates = expandRecurrence(
    startDate: startDate,
    pattern: pattern,
    endDate: endDate,
    daysOfWeek: daysOfWeek,
    intervalDays: intervalDays,
  );

  final anchor = _parseCalendarDate(_offsetAnchorDate);
  return dates
      .map((d) => _parseCalendarDate(d).difference(anchor).inDays)
      .toList();
}
