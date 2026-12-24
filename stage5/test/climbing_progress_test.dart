import 'package:flutter_test/flutter_test.dart';
import 'package:stage5/core/enums.dart';
import 'package:stage5/features/progress/domain/climbing_progress.dart';
import 'package:stage5/features/workouts/domain/climbing.dart';
import 'package:stage5/features/workouts/domain/workout_instance.dart';
import 'package:stage5/features/workouts/domain/workout_template.dart';
import 'support/climbing_progress_fixtures.dart';

void main() {
  test('workout type counts use completed sessions, range and selection', () {
    final report = ClimbingProgressReport(
      range: ProgressPreset.month.range(DateTime(2026, 11, 7)),
      sessions: [
        progressSession(id: 'limit'),
        progressSession(id: 'power', workoutType: WorkoutType.climbingPower),
        progressSession(
            id: 'power-unrecorded',
            workoutType: WorkoutType.climbingPower,
            freeCounts: false,
            sent: null),
        progressSession(id: 'previous', date: DateTime(2026, 10, 1)),
      ],
    );
    expect(report.current.workoutTypeCounts,
        {WorkoutType.climbingLimit: 1, WorkoutType.climbingPower: 2});
    expect(report.sentOnly().current.workoutTypeCounts,
        report.current.workoutTypeCounts);
    expect(
      report.excluding({('athlete', 'power')}).current.workoutTypeCounts,
      {WorkoutType.climbingLimit: 1, WorkoutType.climbingPower: 1},
    );
    expect(ClimbingSummary([]).workoutTypeCounts, isEmpty);
  });

  group('progress dates', () {
    for (final interval in ProgressInterval.values) {
      for (final range in [
        ProgressRange(start: DateTime(2024), end: DateTime(2024, 12, 31)),
        ProgressRange(start: DateTime(2023, 12, 30), end: DateTime(2024, 3, 2)),
        ProgressRange(start: DateTime(2026, 3, 7), end: DateTime(2026, 3, 10)),
        ProgressRange(start: DateTime(2026, 11, 7), end: DateTime(2026, 11, 7)),
      ]) {
        test('${interval.name} intervals partition ${range.label}', () {
          final sessions = [
            for (var day = 0; day < range.days; day++)
              progressSession(
                id: '$day',
                date: DateTime(
                  range.start.year,
                  range.start.month,
                  range.start.day + day,
                  23,
                  59,
                ),
              ),
            progressSession(id: 'previous', date: range.previous.end),
            progressSession(id: 'after', date: range.endExclusive),
          ];
          final report =
              ClimbingProgressReport(range: range, sessions: sessions);
          final buckets = report.bucketsFor(interval);
          expect(buckets.first.range.start, range.start);
          expect(buckets.last.range.end, range.end);
          expect(
            buckets
                .expand((bucket) => bucket.summary.sessions)
                .map((session) => session.instanceId)
                .toSet(),
            {for (var day = 0; day < range.days; day++) '$day'},
          );
          expect(buckets.fold<int>(0, (sum, b) => sum + b.summary.sessionCount),
              range.days);
          expect(
              buckets.fold<int>(0, (sum, b) => sum + b.range.days), range.days);
          expect(
            buckets.fold<int>(0, (sum, b) => sum + b.summary.recordedClimbs!),
            report.current.recordedClimbs,
          );
          expect(report.previous.sessionCount, 1);
          for (var index = 1; index < buckets.length; index++) {
            final start = buckets[index].range.start;
            expect(buckets[index - 1].range.endExclusive, start);
            switch (interval) {
              case ProgressInterval.day:
                expect(buckets[index].range.days, 1);
              case ProgressInterval.week:
                expect(start.weekday, DateTime.monday);
              case ProgressInterval.month:
                expect(start.day, 1);
              case ProgressInterval.year:
                expect(start.month, 1);
                expect(start.day, 1);
            }
          }
          if (interval == ProgressInterval.day) {
            expect(buckets, hasLength(range.days));
          }
        });
      }
    }
    test('calendar months clip partial boundaries and include leap day', () {
      final report = ClimbingProgressReport(
        range: ProgressRange(
          start: DateTime(2024, 1, 31),
          end: DateTime(2024, 3, 2),
        ),
        sessions: [],
      );
      expect(
        report.bucketsFor(ProgressInterval.month).map((b) => b.range.days),
        [1, 29, 2],
      );
      expect(report.bucketsFor(ProgressInterval.year), hasLength(1));
      expect(report.bucketsFor(ProgressInterval.day), hasLength(32));
    });
    for (final range in [
      ProgressPreset.week.range(DateTime(2026, 11, 7)),
      ProgressPreset.fortnight.range(DateTime(2026, 11, 7)),
      ProgressPreset.month.range(DateTime(2026, 11, 7)),
      ProgressPreset.year.range(DateTime(2024, 2, 29)),
      ProgressRange(start: DateTime(2026, 3, 7), end: DateTime(2026, 3, 9)),
      ProgressRange(start: DateTime(2026, 11, 7), end: DateTime(2026, 11, 7)),
    ]) {
      test(
          '${range.label} groups calendar weeks without gaps or duplicate completions',
          () {
        final report = ClimbingProgressReport(
          range: range,
          sessions: [
            for (var day = 0; day < range.days; day++)
              progressSession(
                id: '$day',
                date: DateTime(
                  range.start.year,
                  range.start.month,
                  range.start.day + day,
                ),
              ),
            progressSession(id: 'previous', date: range.previous.end),
          ],
        );
        final weeks = report.weeklyBuckets;
        expect(weeks.first.range.start, range.start);
        expect(weeks.last.range.end, range.end);
        expect(
          weeks.expand((week) => week.summary.sessions).length,
          range.days,
        );
        expect(
          weeks
              .expand((week) => week.summary.sessions)
              .map((session) => session.instanceId)
              .toSet()
              .length,
          range.days,
        );
        for (var index = 0; index < weeks.length; index++) {
          expect(weeks[index].range.days, lessThanOrEqualTo(7));
          if (index > 0) {
            expect(weeks[index].range.start.weekday, DateTime.monday);
            expect(
              weeks[index - 1].range.endExclusive,
              weeks[index].range.start,
            );
          }
        }
      });
    }
    for (final preset in ProgressPreset.values) {
      test('${preset.label} includes today and has a consecutive comparison',
          () {
        final range = preset.range(DateTime(2026, 11, 7, 14));
        expect(range.days, preset.days ?? 365);
        expect(range.end, DateTime(2026, 11, 7));
        expect(range.previous.days, range.days);
        expect(range.previous.endExclusive, range.start);
        expect(range.contains(DateTime(2026, 11, 7, 23, 59)), isTrue);
        expect(range.contains(DateTime(2026, 11, 8)), isFalse);
        expect(
          range.contains(
            range.start.subtract(const Duration(milliseconds: 1)),
          ),
          isFalse,
        );
      });
    }
    test('leap-year range and calendar-day counts are inclusive', () {
      expect(ProgressPreset.year.range(DateTime(2024, 2, 29)).days, 366);
      expect(
        ProgressRange(start: DateTime(2026, 3, 7), end: DateTime(2026, 3, 9))
            .days,
        3,
      );
      expect(
        ProgressRange(
          start: DateTime(2026, 11, 1),
          end: DateTime(2026, 11, 1),
        ).days,
        1,
      );
    });
    test('rejects reversed or more than 366 day ranges', () {
      expect(
        () => ProgressRange(start: DateTime(2026, 2), end: DateTime(2026, 1)),
        throwsArgumentError,
      );
      expect(
        () => ProgressRange(start: DateTime(2025), end: DateTime(2026, 1, 2)),
        throwsArgumentError,
      );
    });
    for (final preset in ProgressPreset.values) {
      test(
          '${preset.label} buckets cover the range without gaps or duplicate sessions',
          () {
        final range = preset.range(DateTime(2026, 11, 7));
        final report = ClimbingProgressReport(
          range: range,
          sessions: [
            progressSession(id: 'start', date: range.start),
            progressSession(id: 'end', date: range.end),
            progressSession(id: 'previous', date: range.previous.end),
          ],
        );
        expect(report.buckets.first.range.start, range.start);
        expect(report.buckets.last.range.end, range.end);
        expect(
          report.buckets.fold<int>(0, (sum, b) => sum + b.summary.sessionCount),
          2,
        );
        for (var i = 1; i < report.buckets.length; i++) {
          expect(
            report.buckets[i - 1].range.endExclusive,
            report.buckets[i].range.start,
          );
        }
        expect(report.previous.sessionCount, 1);
      });
    }
  });
  group('climbing interpretation', () {
    test('groups only selected-range workouts by type across programs', () {
      final first =
          progressSession(id: 'first', programId: 'one', programName: 'Plan');
      final previous = progressSession(
        id: 'previous',
        programId: 'one',
        programName: 'Plan',
        date: DateTime(2026, 10, 5),
      );
      final report = ClimbingProgressReport(
        range: ProgressPreset.month.range(DateTime(2026, 11, 7)),
        sessions: [
          first,
          previous,
          progressSession(
            id: 'comparison-only-type',
            workoutType: WorkoutType.climbingConditioning,
            date: DateTime(2026, 10, 5),
          ),
          progressSession(
            id: 'different',
            programId: 'two',
            programName: 'Plan',
            workoutType: WorkoutType.climbingPower,
          ),
          progressSession(id: 'independent'),
        ],
      );
      final groups = report.workoutGroups;
      expect(
        groups.map((group) => group.key).toList(),
        ['type:climbingPower', 'type:climbingLimit'],
      );
      final limit = groups.last;
      expect(limit.sessions.map((s) => s.instanceId).toSet(),
          {'first', 'independent'});
      expect(limit.title, 'Climbing - Limit');
      expect(limit.selectionValue({}), isTrue);
      expect(limit.selectionValue({first.selectionKey}), isNull);
      expect(
        limit.selectionValue({for (final s in limit.sessions) s.selectionKey}),
        isFalse,
      );
      expect(
        limit.selectionValue({('other', first.instanceId)}),
        isTrue,
      );
      expect(first.programLabel, 'Plan');
      expect(progressSession().programLabel, 'Independent workout');
      expect(progressSession(programId: 'unavailable').programLabel,
          'Program details unavailable');
      expect(progressProgramId(progressInstance()), isNull);
      expect(
        progressProgramId(progressInstance(programInstanceId: 'assignment')),
        'program',
      );
      expect(progressProgramId(progressInstance(programVersion: 1)), 'program');
    });
    test(
        'selection filters the current period only and never crosses athlete identity',
        () {
      final current = progressSession();
      final previous =
          progressSession(id: 'previous', date: DateTime(2026, 10, 5));
      final other = ClimbingSession.fromWorkout(
        progressInstance(id: current.instanceId, athlete: 'other'),
        progressVersion(),
      )!;
      final report = ClimbingProgressReport(
        range: ProgressPreset.month.range(DateTime(2026, 11, 7)),
        sessions: [current, previous, other],
      );
      final selected =
          report.excluding({current.selectionKey, previous.selectionKey});
      expect(selected.current.sessionCount, 1);
      expect(selected.current.sessions.single.athleteId, 'other');
      expect(selected.previous.sessionCount, 1);
      expect(selected.current.recordedClimbs, 9);
      expect(
        selected.buckets
            .fold<int>(0, (sum, bucket) => sum + bucket.summary.sessionCount),
        1,
      );
    });
    test(
        'separates grades, counts whole rows, and never infers sends from counts',
        () {
      final summary = ClimbingSummary([progressSession()]);
      expect(summary.sessionCount, 1);
      expect(summary.recordedClimbs, 9);
      expect(
        summary.gradeCounts(ClimbingGradingSystem.vScale),
        {'V2': 3, 'V4': 1, 'V8': 4},
      );
      expect(summary.gradeCounts(ClimbingGradingSystem.yds), {'5.11a': 1});
      expect(summary.highestSend(ClimbingGradingSystem.vScale), 'V4');
      expect(summary.highestSend(ClimbingGradingSystem.yds), '5.11a');
      expect(summary.incompleteSessions, 1);
      expect(summary.sessions.single.circuits.single.completedRows, 1);
      expect(summary.sessions.single.circuits.single.totalRows, 2);
    });
    test('canonical ordering is not lexical and ties do not add sends', () {
      final summary = ClimbingSummary([
        progressSession(id: 'v9', grade: 'V9'),
        progressSession(id: 'v10', grade: 'V10'),
        progressSession(id: 'unsent', grade: 'V14', sent: false),
      ]);
      expect(summary.highestSend(ClimbingGradingSystem.vScale), 'V10');
      expect(
        summary.gradeCounts(ClimbingGradingSystem.vScale).keys.toList(),
        ['V2', 'V8', 'V9', 'V10', 'V14'],
      );
    });
    test('rest-only circuits have no climbing performance denominator', () {
      final block = ClimbingCircuitBlock(
        blockId: 'rests',
        sortOrder: 0,
        slotId: 'rests',
        rows: const [
          ClimbingCircuitRow.rest(rowId: 'rest', durationSeconds: 20),
        ],
      );
      final version = WorkoutTemplateVersion(
          versionNumber: 1, publishedAt: DateTime(2026), blocks: [block]);
      final session = ClimbingSession.fromWorkout(
          progressInstance(actuals: [
            ExerciseActual(
                slotId: 'rests',
                exerciseId: climbingCircuitExerciseId,
                mode: ExerciseMode.reps,
                climbingType: 'climbingCircuit',
                circuitRows: const [
                  ClimbingCircuitResultRow(rowId: 'rest', completed: true),
                ]),
          ]),
          version)!;
      expect(session.circuits, isEmpty);
      expect(session.climbs, isEmpty);
      expect(session.unrecordedBlocks, 0);
    });
    test(
        'rest rows contribute neither climbs, circuit performance nor missing-climb statistics',
        () {
      final circuit = ClimbingCircuitBlock(
        blockId: 'circuit',
        sortOrder: 0,
        slotId: 'circuit',
        rows: const [
          ClimbingCircuitRow.rest(rowId: 'rest-before', durationSeconds: 20),
          ClimbingCircuitRow(
              rowId: 'climb',
              gradingSystem: ClimbingGradingSystem.vScale,
              grade: 'V2',
              climbs: 3),
          ClimbingCircuitRow.rest(rowId: 'rest-after', durationSeconds: 20),
        ],
      );
      final version = WorkoutTemplateVersion(
          versionNumber: 1, publishedAt: DateTime(2026), blocks: [circuit]);
      for (final restCompleted in [true, false]) {
        final session = ClimbingSession.fromWorkout(
            progressInstance(actuals: [
              ExerciseActual(
                  slotId: 'circuit',
                  exerciseId: climbingCircuitExerciseId,
                  mode: ExerciseMode.reps,
                  climbingType: 'climbingCircuit',
                  circuitRows: [
                    ClimbingCircuitResultRow(
                        rowId: 'rest-before', completed: restCompleted),
                    const ClimbingCircuitResultRow(
                        rowId: 'climb', completed: true),
                    ClimbingCircuitResultRow(
                        rowId: 'rest-after', completed: restCompleted),
                  ]),
            ]),
            version)!;
        expect(session.recordedClimbs, 3);
        expect(session.unrecordedBlocks, 0);
        expect(session.circuits.single.completedRows, 1);
        expect(session.circuits.single.totalRows, 1);
        expect(session.circuits.single.prescription.map((r) => r.rowId),
            ['climb']);
        expect(
            ClimbingSummary([session])
                .gradeCounts(ClimbingGradingSystem.vScale),
            {'V2': 3});
      }
    });
    test('optional free results and missing sends remain unrecorded', () {
      final session = progressSession(sent: null, freeCounts: false);
      expect(session.unrecordedBlocks, 3);
      expect(
        ClimbingSummary([session]).highestSend(ClimbingGradingSystem.vScale),
        isNull,
      );
      expect(ClimbingSummary([]).recordedClimbs, isNull);
      expect(session.recordedClimbs, 4);
    });
    test(
        'per-climb free results count once, include sends, and ignore legacy aggregates',
        () {
      final actual = ExerciseActual(
        slotId: 'free',
        exerciseId: freeClimbingExerciseId,
        mode: ExerciseMode.reps,
        climbingType: 'freeClimbing',
        freeRows: const [
          FreeClimbingResultRow(
              rowId: 'sent',
              gradingSystem: ClimbingGradingSystem.vScale,
              grade: 'V6',
              attempts: 3,
              sent: true),
          FreeClimbingResultRow(
              rowId: 'unsent',
              gradingSystem: ClimbingGradingSystem.vScale,
              grade: 'V8',
              attempts: 5,
              sent: false),
          FreeClimbingResultRow(
              rowId: 'legacy',
              gradingSystem: ClimbingGradingSystem.vScale,
              grade: 'V10',
              climbs: 9),
        ],
      );
      final instance = progressInstance(actuals: [actual]);
      final version = WorkoutTemplateVersion(
          versionNumber: 1,
          publishedAt: DateTime(2026),
          blocks: [progressVersion().blocks.last]);
      final session = ClimbingSession.fromWorkout(instance, version)!;
      expect(session.recordedClimbs, 2);
      expect(session.routes.map((route) => route.attempts), [3, 5]);
      final summary = ClimbingSummary([session]);
      expect(summary.highestGrade(ClimbingGradingSystem.vScale), 'V8');
      expect(summary.highestSend(ClimbingGradingSystem.vScale), 'V6');
      expect(summary.gradeCounts(ClimbingGradingSystem.vScale),
          {'V6': 1, 'V8': 1});
      final filtered = ClimbingSummary([session.sentOnly()]);
      expect(filtered.recordedClimbs, 1);
      expect(filtered.highestGrade(ClimbingGradingSystem.vScale), 'V6');
      expect(filtered.gradeCounts(ClimbingGradingSystem.vScale), {'V6': 1});
    });
    test('unsent routes count once by default and zero with sent-only filter',
        () {
      WorkoutTemplateVersion routeVersion = WorkoutTemplateVersion(
        versionNumber: 1,
        publishedAt: DateTime(2026),
        blocks: [progressVersion().blocks.first],
      );
      for (final sent in [null, false]) {
        final instance = progressInstance(sent: sent);
        final session = ClimbingSession.fromWorkout(instance, routeVersion)!;
        expect(session.recordedClimbs, sent == null ? null : 1);
        expect(
          ClimbingSummary([session]).recordedFor(ClimbingGradingSystem.vScale),
          sent == null ? null : 1,
        );
        expect(session.sentOnly().recordedClimbs, sent == null ? null : 0);
      }
    });
    test('legacy grades are excluded, not converted from colors', () {
      final version = WorkoutTemplateVersion(
        versionNumber: 1,
        publishedAt: DateTime(2026),
        blocks: [
          ClimbingRouteBlock(
            blockId: 'route',
            sortOrder: 0,
            route: progressVersion().blocks.first.slots.single,
            grade: 'V20',
            color: 'Blue',
          ),
        ],
      );
      final summary = ClimbingSummary(
        [ClimbingSession.fromWorkout(progressInstance(), version)!],
      );
      expect(summary.sessions.single.legacyRoutes, 1);
      expect(summary.highestSend(ClimbingGradingSystem.vScale), isNull);
      expect(summary.recordedClimbs, isNull);
    });
    test('completed time is used instead of scheduled date', () {
      expect(progressSession().date, DateTime(2026, 11, 6, 12));
    });
    test('circuit comparators keep changed pinned versions separate', () {
      expect(
        progressSession(version: 1).circuits.single.key,
        isNot(progressSession(version: 2).circuits.single.key),
      );
    });
    test('climbing-specific workout counts even without climbing blocks', () {
      final version = WorkoutTemplateVersion(
        versionNumber: 1,
        publishedAt: DateTime(2026),
        blocks: [
          StandardExerciseBlock(
            blockId: 'standard',
            sortOrder: 0,
            exercise: ExerciseSlot(
              exerciseId: 'standard',
              sortOrder: 0,
              mode: ExerciseMode.reps,
            ),
          ),
        ],
      );
      final session = ClimbingSession.fromWorkout(progressInstance(), version)!;
      expect(session.workoutType, WorkoutType.climbingLimit);
      expect(session.climbs, isEmpty);
      expect(ClimbingSummary([session]).sessionCount, 1);
    });
    test(
        'climbing blocks count in every workout type without counting strength',
        () {
      final climbing = progressVersion();
      final mixed = WorkoutTemplateVersion(
        versionNumber: 1,
        publishedAt: DateTime(2026),
        blocks: [
          ...climbing.blocks,
          StandardExerciseBlock(
            blockId: 'strength',
            sortOrder: climbing.blocks.length,
            exercise: ExerciseSlot(
              exerciseId: 'strength',
              sortOrder: 0,
              mode: ExerciseMode.reps,
            ),
          ),
        ],
      );
      final baseline =
          ClimbingSession.fromWorkout(progressInstance(), climbing)!;
      for (final type in WorkoutType.values) {
        final session = ClimbingSession.fromWorkout(
          progressInstance(workoutType: type),
          mixed,
        )!;
        expect(session.workoutType, type);
        expect(session.recordedClimbs, baseline.recordedClimbs);
        expect(session.routes.length, baseline.routes.length);
        expect(session.circuits.length, baseline.circuits.length);
        expect(session.unrecordedBlocks, baseline.unrecordedBlocks);
        expect(session.rpe, 7);
        for (final block in climbing.blocks) {
          expect(
            ClimbingSession.fromWorkout(
              progressInstance(workoutType: type),
              WorkoutTemplateVersion(
                versionNumber: 1,
                publishedAt: DateTime(2026),
                blocks: [block.copyWithSortOrder(0)],
              ),
            )!
                .recordedClimbs,
            greaterThan(0),
            reason: '${type.name}: ${block.type.name}',
          );
        }
        expect(
          ClimbingSession.fromWorkout(
                progressInstance(workoutType: type),
                WorkoutTemplateVersion(
                  versionNumber: 1,
                  publishedAt: DateTime(2026),
                  blocks: [mixed.blocks.last.copyWithSortOrder(0)],
                ),
              ) !=
              null,
          type.isClimbing,
        );
      }
    });
    test('mismatched row manifests fail instead of producing plausible totals',
        () {
      final instance = progressInstance();
      instance.actualsBySlot['circuit'] = ExerciseActual(
        slotId: 'circuit',
        exerciseId: climbingCircuitExerciseId,
        mode: ExerciseMode.reps,
        climbingType: 'climbingCircuit',
        circuitRows: const [
          ClimbingCircuitResultRow(rowId: 'wrong', completed: true),
        ],
      );
      expect(
        () => ClimbingSession.fromWorkout(instance, progressVersion()),
        throwsArgumentError,
      );
    });
  });
}
