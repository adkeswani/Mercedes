import 'package:stage5/core/enums.dart';
import 'package:stage5/features/workouts/domain/workout_block.dart';
import 'package:stage5/features/workouts/domain/workout_instance.dart';

int? parseActivityInteger(
  String text, {
  required String label,
  required int minimum,
  bool requiredValue = false,
}) {
  final trimmed = text.trim();
  if (trimmed.isEmpty && !requiredValue) return null;
  final value =
      RegExp(r'^[0-9]+$').hasMatch(trimmed) ? int.tryParse(trimmed) : null;
  if (value == null || value < minimum) {
    throw FormatException('$label must be a whole number of $minimum or more.');
  }
  return value;
}

String? activityIntegerError(String? text,
    {required String label, required int minimum, bool requiredValue = false}) {
  try {
    parseActivityInteger(text ?? '',
        label: label, minimum: minimum, requiredValue: requiredValue);
    return null;
  } on FormatException catch (error) {
    return error.message;
  }
}

ExerciseActual activityActualFromInput(
    WorkoutBlock block, ExerciseSlot slot, Map<String, dynamic> input) {
  final climbing = block is ClimbingRouteBlock;
  final amrap = block is AmrapBlock || slot.mode == ExerciseMode.amrap;
  final timed = block is TimedIntervalBlock || slot.mode == ExerciseMode.time;
  int? number(String key, String label, int minimum,
          {bool requiredValue = false}) =>
      parseActivityInteger(input[key] as String? ?? '',
          label: label, minimum: minimum, requiredValue: requiredValue);
  final repsMode = recordsRepsAndWeight(block, slot);
  final actual = ExerciseActual(
    slotId: slot.slotId,
    exerciseId: slot.exerciseId,
    mode: slot.mode,
    sets: repsMode ? number('sets', 'Sets', 1) : null,
    reps: repsMode ? number('reps', 'Reps', 1, requiredValue: true) : null,
    weight: repsMode
        ? number('weight', 'Weight (lb)', 0, requiredValue: true)
        : null,
    durationSeconds: timed ? number('durationSeconds', 'Duration', 0) : null,
    roundsCompleted: amrap ? number('roundsCompleted', 'Rounds', 0) : null,
    attempts: climbing ? number('attempts', 'Attempts', 0) : null,
    sent: climbing ? input['sent'] as bool? ?? false : null,
    restSeconds: input['restSeconds'] as int?,
  );
  actual.validateForBlock(block, slot: slot);
  return actual;
}

Map<String, dynamic> initialActivityInput(
        WorkoutBlock block, ExerciseSlot slot, ExerciseActual? actual) =>
    {
      'sets': (actual == null ? slot.sets : actual.sets)?.toString() ?? '',
      'reps': (actual == null ? slot.reps : actual.reps)?.toString() ?? '',
      'weight':
          (actual == null ? slot.weight : actual.weight)?.toString() ?? '',
      'durationSeconds':
          (actual == null ? slot.durationSeconds : actual.durationSeconds)
                  ?.toString() ??
              '',
      'attempts': (actual == null && block is ClimbingRouteBlock
                  ? block.targetAttempts
                  : actual?.attempts)
              ?.toString() ??
          '',
      'roundsCompleted': actual?.roundsCompleted?.toString() ?? '',
      'sent': actual?.sent ?? false,
      'restSeconds': actual?.restSeconds,
    };
