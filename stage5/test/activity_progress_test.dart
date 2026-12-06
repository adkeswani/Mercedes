import 'package:flutter_test/flutter_test.dart';
import 'package:stage5/core/enums.dart';
import 'package:stage5/features/progress/domain/activity_progress.dart';
import 'package:stage5/features/progress/domain/climbing_progress.dart';
import 'package:stage5/features/workouts/domain/workout_instance.dart';
import 'package:stage5/features/workouts/domain/workout_template.dart';
import 'support/climbing_progress_fixtures.dart';

void main() {
  final slot = ExerciseSlot(
      exerciseId: 'instructions',
      slotId: 'bench',
      exerciseName: 'Bench press',
      sortOrder: 0,
      mode: ExerciseMode.reps);
  final version = WorkoutTemplateVersion(
      versionNumber: 1,
      publishedAt: DateTime(2026),
      blocks: [
        StandardExerciseBlock(
            blockId: 'strength', sortOrder: 0, exercise: slot),
        FreeClimbingBlock(blockId: 'climbing', sortOrder: 1, slotId: 'climb'),
      ]);
  final actual = ExerciseActual(
      exerciseId: 'instructions',
      slotId: 'bench',
      mode: ExerciseMode.reps,
      reps: 8,
      weight: 0);

  test('charts each differing set separately, but legacy aggregates only once',
      () {
    final observations = ActivityObservation.fromWorkout(
        progressInstance(actuals: [
          ExerciseActual(
            exerciseId: actual.exerciseId,
            slotId: actual.slotId,
            mode: actual.mode,
            setResults: const [
              ExerciseSetActual(reps: 8, weight: 50),
              ExerciseSetActual(reps: 6, weight: 55),
            ],
          )
        ]),
        version,
        workoutName: 'Workout');
    expect(observations.map(ActivityMetric.reps.value), [8, 6]);
    expect(observations.map(ActivityMetric.weight.value), [50, 55]);
    expect(observations.map((o) => o.recordingLabel), ['Set 1', 'Set 2']);
    expect(observations.map((o) => o.selectionKey).toSet(), hasLength(1));
    final legacy = ActivityObservation.fromWorkout(
        progressInstance(actuals: [actual]), version,
        workoutName: 'Workout');
    expect(legacy, hasLength(1));
    expect(legacy.single.recordingLabel,
        contains('individual sets were not recorded'));
    expect(legacy.single.sourceLabel,
        'Independent workouts / Workout / Bench press');
    expect(legacy.single.recordingLabel, isNot(contains('Legacy')));
  });

  test(
      'includes generic activities inside climbing workouts without treating climbing as reps',
      () {
    final observations = ActivityObservation.fromWorkout(
        progressInstance(actuals: [actual]), version,
        workoutName: 'Mixed workout');
    expect(observations, hasLength(1));
    expect(observations.single.name, 'Bench press');
    expect(ActivityMetric.weight.value(observations.single), 0);
  });

  test(
      'one source selection includes repeats; cross-program grouping is explicit',
      () {
    final observations = [
      for (final (id, program) in [('a', 'one'), ('b', 'one'), ('c', 'two')])
        ...ActivityObservation.fromWorkout(
            progressInstance(
                id: id,
                programId: program,
                programVersion: 1,
                actuals: [actual]),
            version,
            workoutName: 'Workout',
            programName: program),
    ];
    final report = ActivityProgressReport(
        ProgressRange(
            start: DateTime(2026, 11, 1), end: DateTime(2026, 11, 30)),
        observations);
    expect(report.activities, hasLength(2));
    expect(report.selected({observations.first.selectionKey}), hasLength(2));
    expect(report.selected(report.activities.keys.toSet()), hasLength(3));
    expect(report.selected({}), isEmpty);
  });

  test(
      'rejects wrong pinned versions or result identity and preserves missing observations',
      () {
    expect(
        () => ActivityObservation.fromWorkout(
            progressInstance(version: 2, actuals: [actual]), version,
            workoutName: 'Workout'),
        throwsStateError);
    final observation = ActivityObservation.fromWorkout(
            progressInstance(actuals: []), version,
            workoutName: 'Workout')
        .single;
    expect(ActivityMetric.weight.value(observation), isNull);
    expect(
        () => ActivityObservation.fromWorkout(
            progressInstance(actuals: [
              ExerciseActual(
                  exerciseId: 'wrong',
                  slotId: 'bench',
                  mode: ExerciseMode.reps,
                  reps: 8,
                  weight: 50),
            ]),
            version,
            workoutName: 'Workout'),
        throwsStateError);
  });
}
