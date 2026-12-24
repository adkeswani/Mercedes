import 'package:stage5/core/enums.dart';
import 'package:stage5/features/programs/domain/program.dart';
import 'package:stage5/features/workouts/data/workout_local_day.dart';
import 'package:stage5/features/workouts/domain/climbing.dart';
import 'package:stage5/features/workouts/domain/workout_instance.dart';
import 'package:stage5/features/workouts/domain/workout_template.dart';

enum ProgressPreset {
  week('Last 7 days', 7),
  fortnight('Last 14 days', 14),
  month('Last 30 days', 30),
  year('Last 12 months', null);

  const ProgressPreset(this.label, this.days);
  final String label;
  final int? days;

  ProgressRange range(DateTime now) => ProgressRange(
        start: days == null
            ? _yearStart(now)
            : DateTime(now.year, now.month, now.day - days! + 1),
        end: now,
      );

  static DateTime _yearStart(DateTime now) {
    final exclusive = DateTime(now.year, now.month, now.day + 1);
    final lastDay = DateTime(exclusive.year - 1, exclusive.month + 1, 0).day;
    return DateTime(
      exclusive.year - 1,
      exclusive.month,
      exclusive.day > lastDay ? lastDay : exclusive.day,
    );
  }
}

enum ProgressInterval {
  day('Day'),
  week('Week'),
  month('Month'),
  year('Year');

  const ProgressInterval(this.label);
  final String label;

  DateTime nextBoundary(DateTime start) => switch (this) {
        day => DateTime(start.year, start.month, start.day + 1),
        week =>
          DateTime(start.year, start.month, start.day + 8 - start.weekday),
        month => DateTime(start.year, start.month + 1),
        year => DateTime(start.year + 1),
      };
}

class ProgressRange {
  ProgressRange({required DateTime start, required DateTime end})
      : start = DateTime(start.year, start.month, start.day),
        end = DateTime(end.year, end.month, end.day) {
    if (days < 1 || days > 366) {
      throw ArgumentError('Select a range of 1 to 366 days.');
    }
  }

  final DateTime start;
  final DateTime end;
  DateTime get endExclusive => DateTime(end.year, end.month, end.day + 1);
  int get days =>
      DateTime.utc(end.year, end.month, end.day)
          .difference(DateTime.utc(start.year, start.month, start.day))
          .inDays +
      1;
  ProgressRange get previous => ProgressRange(
        start: DateTime(start.year, start.month, start.day - days),
        end: DateTime(start.year, start.month, start.day - 1),
      );
  bool contains(DateTime date) =>
      !date.isBefore(start) && date.isBefore(endExclusive);
  String get label => '${calendarDate(start)} to ${calendarDate(end)}';

  @override
  bool operator ==(Object other) =>
      other is ProgressRange && start == other.start && end == other.end;
  @override
  int get hashCode => Object.hash(start, end);
}

class RecordedClimbs {
  const RecordedClimbs(this.system, this.grade, this.count, {this.sent = true});
  final ClimbingGradingSystem system;
  final String grade;
  final int count;
  final bool sent;
}

class RoutePerformance {
  const RoutePerformance({
    required this.system,
    required this.grade,
    required this.sent,
    required this.attempts,
    required this.name,
  });
  final ClimbingGradingSystem system;
  final String grade;
  final bool? sent;
  final int? attempts;
  final String name;
}

class CircuitPerformance {
  const CircuitPerformance({
    required this.key,
    required this.name,
    required this.prescription,
    required this.completedRows,
    required this.totalRows,
  });
  final String key;
  final String name;
  final List<ClimbingCircuitRow> prescription;
  final int completedRows;
  final int totalRows;
}

class ClimbingSession {
  const ClimbingSession({
    required this.instanceId,
    required this.athleteId,
    required this.templateId,
    required this.version,
    required this.date,
    required this.climbs,
    required this.routes,
    required this.circuits,
    required this.unrecordedBlocks,
    required this.legacyRoutes,
    required this.workoutType,
    this.workoutName = 'Workout',
    this.programId,
    this.programName,
    this.rpe,
  });
  final String instanceId;
  final String athleteId;
  final String workoutName;
  final String? programId;
  final String? programName;
  final int? rpe;
  String get programLabel => programId == null
      ? 'Independent workout'
      : programName ?? 'Program details unavailable';
  final WorkoutType workoutType;
  (String, String) get selectionKey => (athleteId, instanceId);
  final String templateId;
  final int version;
  final DateTime date;
  final List<RecordedClimbs> climbs;
  final List<RoutePerformance> routes;
  final List<CircuitPerformance> circuits;
  final int unrecordedBlocks;
  final int legacyRoutes;
  String get sourceLabel => '$workoutName ${calendarDate(date)}';
  int? get recordedClimbs => climbs.isEmpty
      ? null
      : climbs.fold<int>(0, (sum, entry) => sum + entry.count);

  ClimbingSession sentOnly() => ClimbingSession(
        instanceId: instanceId,
        athleteId: athleteId,
        templateId: templateId,
        version: version,
        date: date,
        workoutName: workoutName,
        programId: programId,
        programName: programName,
        workoutType: workoutType,
        rpe: rpe,
        climbs: [
          for (final climb in climbs)
            RecordedClimbs(
              climb.system,
              climb.grade,
              climb.sent ? climb.count : 0,
              sent: climb.sent,
            ),
        ],
        routes: routes.where((route) => route.sent == true).toList(),
        circuits: circuits,
        unrecordedBlocks: unrecordedBlocks,
        legacyRoutes: legacyRoutes,
      );

  static ClimbingSession? fromWorkout(
    WorkoutInstance instance,
    WorkoutTemplateVersion version, {
    String workoutName = 'Workout',
    String? programName,
    bool isIndividualWorkouts = false,
  }) {
    if (!instance.isCompleted) return null;
    if (instance.workoutTemplateVersion != version.versionNumber) {
      throw StateError(
        'Progress requires the workout instance\'s pinned version',
      );
    }
    final blocks = version.blocks
        .where(
          (block) =>
              block is ClimbingRouteBlock ||
              block is ClimbingCircuitBlock ||
              block is FreeClimbingBlock,
        )
        .toList();
    if (blocks.isEmpty && !instance.workoutType.isClimbing) return null;
    if (instance.completedAt == null) {
      throw StateError(
        'Completed workout ${instance.id} has no completion time',
      );
    }
    final climbs = <RecordedClimbs>[];
    final routes = <RoutePerformance>[];
    final circuits = <CircuitPerformance>[];
    var unrecorded = 0;
    var legacy = 0;
    for (final block in blocks) {
      final slot = block.slots.single;
      var actual = instance.actualsBySlot[slot.slotId];
      // Legacy exercise-ID results can only be joined to an unambiguous slot.
      if (actual == null &&
          version.exerciseSlots
                  .where((s) => s.exerciseId == slot.exerciseId)
                  .length ==
              1) {
        final candidates = instance.actuals
            .where(
              (a) => !a.hasExplicitSlotId && a.exerciseId == slot.exerciseId,
            )
            .toList();
        if (candidates.length == 1) actual = candidates.single;
      }
      if (block is ClimbingRouteBlock && block.gradingSystem == null) {
        legacy++;
        continue;
      }
      if (block is ClimbingCircuitBlock &&
          block.rows.every((row) => row.isRest)) {
        actual?.validateForBlock(block);
        continue;
      }
      if (actual == null) {
        unrecorded++;
        continue;
      }
      if (actual.exerciseId != slot.exerciseId) {
        throw StateError(
          'Result ${slot.slotId} does not match its pinned exercise',
        );
      }
      actual.validateForBlock(block);
      if (block is ClimbingRouteBlock) {
        final system = block.gradingSystem!;
        validateClimbingGrade(system, block.grade);
        routes.add(
          RoutePerformance(
            system: system,
            grade: block.grade,
            sent: actual.sent,
            attempts: actual.attempts,
            name: block.title ?? slot.exerciseName ?? 'Single route',
          ),
        );
        if (actual.sent == null) {
          unrecorded++;
        } else {
          climbs
              .add(RecordedClimbs(system, block.grade, 1, sent: actual.sent!));
        }
      } else if (block is ClimbingCircuitBlock) {
        var completed = 0;
        for (var i = 0; i < block.rows.length; i++) {
          final row = block.rows[i];
          if (row.isRest) continue;
          if (actual.circuitRows![i].completed) {
            completed++;
            climbs
                .add(RecordedClimbs(row.gradingSystem, row.grade, row.climbs));
          } else {
            // An unchecked row does not tell us its partial climb count.
            unrecorded++;
          }
        }
        circuits.add(
          CircuitPerformance(
            key:
                '${instance.workoutTemplateId}/${version.versionNumber}/${block.blockId}',
            name: block.title ?? 'Climbing Circuit',
            prescription: block.rows.where((row) => !row.isRest).toList(),
            completedRows: completed,
            totalRows: block.rows.where((row) => !row.isRest).length,
          ),
        );
      } else if (block is FreeClimbingBlock) {
        if (!actual.freeRows!.any((row) => !row.isLegacy)) unrecorded++;
        for (final row in actual.freeRows!) {
          if (row.isLegacy) continue;
          climbs.add(
            RecordedClimbs(row.gradingSystem, row.grade, 1, sent: row.sent!),
          );
          routes.add(
            RoutePerformance(
              system: row.gradingSystem,
              grade: row.grade,
              sent: row.sent,
              attempts: row.attempts,
              name: 'Free climb',
            ),
          );
        }
      }
    }
    return ClimbingSession(
      instanceId: instance.id,
      athleteId: instance.athleteId,
      workoutName: workoutName,
      programId: progressProgramId(
        instance,
        isIndividualWorkouts: isIndividualWorkouts,
      ),
      programName: programName,
      workoutType: instance.workoutType,
      rpe: instance.rpe,
      templateId: instance.workoutTemplateId,
      version: version.versionNumber,
      date: instance.completedAt!.toLocal(),
      climbs: List.unmodifiable(climbs),
      routes: List.unmodifiable(routes),
      circuits: List.unmodifiable(circuits),
      unrecordedBlocks: unrecorded,
      legacyRoutes: legacy,
    );
  }
}

// Resolve the marker before treating a reserved reference as a grouping:
// legacy ad-hoc instances in a colliding ordinary program stay independent.
String? progressProgramId(
  WorkoutInstance instance, {
  bool isIndividualWorkouts = false,
}) =>
    instance.resolvedProgramInstanceId != null ||
            instance.programVersion > 0 ||
            (isIndividualWorkouts &&
                instance.programId ==
                    Program.individualWorkoutsId(instance.athleteId))
        ? instance.programId
        : null;

class ProgressWorkoutGroup {
  ProgressWorkoutGroup({
    required this.key,
    required this.title,
    required List<ClimbingSession> sessions,
  }) : sessions = List.unmodifiable(sessions);
  final String key;
  final String title;
  final List<ClimbingSession> sessions;

  bool? selectionValue(Set<(String, String)> excluded) {
    final included = sessions
        .where((session) => !excluded.contains(session.selectionKey))
        .length;
    if (included == 0) return false;
    if (included == sessions.length) return true;
    return null;
  }
}

class ClimbingSummary {
  ClimbingSummary(Iterable<ClimbingSession> source)
      : sessions = List.unmodifiable(source);
  final List<ClimbingSession> sessions;
  int get sessionCount => sessions.length;
  Map<WorkoutType, int> get workoutTypeCounts => {
        for (final type in WorkoutType.values)
          if (sessions.any((session) => session.workoutType == type))
            type:
                sessions.where((session) => session.workoutType == type).length,
      };
  int get incompleteSessions => sessions
      .where((s) => s.unrecordedBlocks > 0 || s.legacyRoutes > 0)
      .length;
  int? get recordedClimbs {
    final values = sessions.map((s) => s.recordedClimbs).whereType<int>();
    return values.isEmpty ? null : values.fold<int>(0, (a, b) => a + b);
  }

  Map<String, int> gradeCounts(ClimbingGradingSystem system) {
    final counts = <String, int>{};
    for (final session in sessions) {
      for (final entry in session.climbs.where((c) => c.system == system)) {
        if (entry.count > 0) {
          counts.update(
            entry.grade,
            (n) => n + entry.count,
            ifAbsent: () => entry.count,
          );
        }
      }
    }
    return {
      for (final grade in system.grades)
        if (counts.containsKey(grade)) grade: counts[grade]!,
    };
  }

  String? highestSend(ClimbingGradingSystem system) {
    final grades = [
      for (final session in sessions)
        for (final route in session.routes)
          if (route.system == system && route.sent == true) route.grade,
    ];
    if (grades.isEmpty) return null;
    grades.sort(
      (a, b) => system.grades.indexOf(a).compareTo(system.grades.indexOf(b)),
    );
    return grades.last;
  }

  String? highestGrade(ClimbingGradingSystem system) {
    final grades = [
      for (final session in sessions)
        for (final route in session.routes)
          if (route.system == system &&
              (route.sent != null || (route.attempts ?? 0) > 0))
            route.grade,
    ];
    if (grades.isEmpty) return null;
    grades.sort(
      (a, b) => system.grades.indexOf(a).compareTo(system.grades.indexOf(b)),
    );
    return grades.last;
  }

  int? recordedFor(ClimbingGradingSystem system) {
    final entries = sessions
        .expand((session) => session.climbs)
        .where((entry) => entry.system == system);
    return entries.isEmpty
        ? null
        : entries.fold<int>(0, (sum, entry) => sum + entry.count);
  }
}

class ProgressBucket {
  ProgressBucket(this.range, this.summary);
  final ProgressRange range;
  final ClimbingSummary summary;
}

class ClimbingProgressReport {
  ClimbingProgressReport({
    required this.range,
    required List<ClimbingSession> sessions,
  })  : current =
            ClimbingSummary(sessions.where((s) => range.contains(s.date))),
        previous = ClimbingSummary(
          sessions.where((s) => range.previous.contains(s.date)),
        );
  final ProgressRange range;
  final ClimbingSummary current;
  final ClimbingSummary previous;

  List<ProgressWorkoutGroup> get workoutGroups {
    final groups = <WorkoutType, List<ClimbingSession>>{};
    for (final session in current.sessions) {
      groups.putIfAbsent(session.workoutType, () => []).add(session);
    }
    return [
      for (final type in WorkoutType.values)
        if (groups[type] case final List<ClimbingSession> sessions)
          ProgressWorkoutGroup(
            key: 'type:${type.name}',
            title: type.label,
            sessions: sessions..sort((a, b) => b.date.compareTo(a.date)),
          ),
    ];
  }

  ClimbingProgressReport excluding(Set<(String, String)> excluded) =>
      ClimbingProgressReport(
        range: range,
        sessions: [
          ...current.sessions
              .where((session) => !excluded.contains(session.selectionKey)),
          ...previous.sessions,
        ],
      );

  ClimbingProgressReport sentOnly() => ClimbingProgressReport(
        range: range,
        sessions: [...current.sessions, ...previous.sessions]
            .map((session) => session.sentOnly())
            .toList(),
      );

  List<ProgressBucket> get buckets {
    final result = <ProgressBucket>[];
    var start = range.start;
    while (!start.isAfter(range.end)) {
      final next = range.days <= 14
          ? DateTime(start.year, start.month, start.day + 1)
          : range.days <= 90
              ? DateTime(start.year, start.month, start.day + 7)
              : DateTime(start.year, start.month + 1);
      final last = DateTime(next.year, next.month, next.day - 1);
      final bucketRange = ProgressRange(
        start: start,
        end: last.isAfter(range.end) ? range.end : last,
      );
      result.add(
        ProgressBucket(
          bucketRange,
          ClimbingSummary(
            current.sessions.where((s) => bucketRange.contains(s.date)),
          ),
        ),
      );
      start = next;
    }
    return result;
  }

  List<ProgressBucket> get weeklyBuckets => bucketsFor(ProgressInterval.week);

  List<ProgressBucket> bucketsFor(ProgressInterval interval) {
    final result = <ProgressBucket>[];
    var start = range.start;
    while (!start.isAfter(range.end)) {
      final next = interval.nextBoundary(start);
      final last = DateTime(next.year, next.month, next.day - 1);
      final bucketRange = ProgressRange(
        start: start,
        end: last.isAfter(range.end) ? range.end : last,
      );
      result.add(
        ProgressBucket(
          bucketRange,
          ClimbingSummary(
            current.sessions
                .where((session) => bucketRange.contains(session.date)),
          ),
        ),
      );
      start = next;
    }
    return result;
  }
}
