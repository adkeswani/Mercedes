import 'package:flutter_test/flutter_test.dart';
import 'package:stage5/core/enums.dart';
import 'package:stage5/features/workouts/domain/activity_recording_input.dart';
import 'package:stage5/features/workouts/domain/workout_block.dart';

void main() {
  ExerciseSlot slot({int? reps, int? weight}) => ExerciseSlot(
      exerciseId: 'bench',
      slotId: 'bench-slot',
      sortOrder: 0,
      mode: ExerciseMode.reps,
      reps: reps,
      weight: weight);

  test(
      'requires whole reps and weight but permits zero added weight and absent sets',
      () {
    final activity = slot();
    final block =
        StandardExerciseBlock(blockId: 'b', sortOrder: 0, exercise: activity);
    final actual =
        activityActualFromInput(block, activity, {'reps': '8', 'weight': '0'});
    expect(actual.reps, 8);
    expect(actual.weight, 0);
    expect(actual.sets, isNull);
    for (final invalid in ['', '0', '-1', '8-12', '2.5', 'eight']) {
      expect(
          () => activityActualFromInput(
              block, activity, {'reps': invalid, 'weight': '0'}),
          throwsFormatException);
    }
    for (final invalid in ['', '-1', '2.5', '50 lb', 'bodyweight']) {
      expect(
          () => activityActualFromInput(
              block, activity, {'reps': '8', 'weight': invalid}),
          throwsFormatException);
    }
    expect(
        () => activityActualFromInput(
            block, activity, {'sets': '0', 'reps': '8', 'weight': '0'}),
        throwsFormatException);
  });

  test(
      'optional prescriptions default results but clearing a field is not a result',
      () {
    final activity = slot(reps: 8, weight: 50);
    final block =
        StandardExerciseBlock(blockId: 'b', sortOrder: 0, exercise: activity);
    final input = initialActivityInput(block, activity, null);
    expect(activityActualFromInput(block, activity, input).weight, 50);
    expect(
        () =>
            activityActualFromInput(block, activity, {...input, 'weight': ''}),
        throwsFormatException);
    expect(activity.copyWith(clearReps: true, clearWeight: true).reps, isNull);
    expect(
        activity.copyWith(clearReps: true, clearWeight: true).weight, isNull);
  });

  test('timed and AMRAP activities do not require reps or weight', () {
    final timed =
        ExerciseSlot(exerciseId: 'hold', sortOrder: 0, mode: ExerciseMode.time);
    final block = TimedIntervalBlock(
        blockId: 't',
        sortOrder: 0,
        slots: [timed],
        rounds: 3,
        workSeconds: 30,
        restSeconds: 10);
    final actual =
        activityActualFromInput(block, timed, {'durationSeconds': '30'});
    expect(actual.durationSeconds, 30);
    expect(actual.weight, isNull);
    final amrap = ExerciseSlot(
        exerciseId: 'laps', sortOrder: 0, mode: ExerciseMode.amrap);
    expect(
        activityActualFromInput(
            AmrapBlock(
                blockId: 'a', sortOrder: 0, slots: [amrap], timeCapSeconds: 60),
            amrap,
            {'roundsCompleted': '3'}).roundsCompleted,
        3);
  });
}
