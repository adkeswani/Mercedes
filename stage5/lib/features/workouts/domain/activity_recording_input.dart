import 'package:stage5/core/enums.dart';
import 'package:stage5/features/workouts/domain/workout_block.dart';
import 'package:stage5/features/workouts/domain/workout_instance.dart';

void validateActivityInputSetCount(Map<String, dynamic> input) {
  final rows = input['setInputs'];
  if (rows is List) validateSetRowCount(rows.length);
  if (rows is String && rows.isNotEmpty) {
    var count = 1;
    for (var i = 0; i < rows.length; i++) {
      if (rows.codeUnitAt(i) == 124) validateSetRowCount(++count);
    }
  }
}

Map<String, dynamic> encodeActivityInput(Map<String, dynamic> input) {
  validateActivityInputSetCount(input);
  return {
    ...input,
    if (input['setInputs'] is List)
      'setInputs': (input['setInputs'] as List)
          .map((row) => '${Uri.encodeComponent(row['reps'] as String)}:'
              '${Uri.encodeComponent(row['weight'] as String)}')
          .join('|'),
  };
}

Map<String, dynamic> decodeActivityInput(Map<String, dynamic> input) {
  validateActivityInputSetCount(input);
  return {
    ...input,
    if (input['setInputs'] is String)
      'setInputs': (input['setInputs'] as String).isEmpty
          ? <Map<String, String>>[]
          : (input['setInputs'] as String).split('|').map((text) {
              final parts = text.split(':');
              if (parts.length != 2) {
                throw const FormatException('Invalid saved set input');
              }
              try {
                return {
                  'reps': Uri.decodeComponent(parts[0]),
                  'weight': Uri.decodeComponent(parts[1]),
                };
              } on ArgumentError {
                throw const FormatException('Invalid saved set input encoding');
              }
            }).toList(),
  };
}

int? parseActivityInteger(
  String text, {
  required String label,
  required int minimum,
  int? maximum,
  bool requiredValue = false,
}) {
  final trimmed = text.trim();
  if (trimmed.isEmpty && !requiredValue) return null;
  final value =
      RegExp(r'^[0-9]+$').hasMatch(trimmed) ? int.tryParse(trimmed) : null;
  if (value == null || value < minimum) {
    throw FormatException('$label must be a whole number of $minimum or more.');
  }
  if (maximum != null && value > maximum) {
    throw FormatException('$label must be $maximum or fewer.');
  }
  return value;
}

String? activityIntegerError(String? text,
    {required String label,
    required int minimum,
    int? maximum,
    bool requiredValue = false}) {
  try {
    parseActivityInteger(text ?? '',
        label: label,
        minimum: minimum,
        maximum: maximum,
        requiredValue: requiredValue);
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
          label: label,
          minimum: minimum,
          maximum: key == 'sets' ? maxSetsPerExercise : null,
          requiredValue: requiredValue);
  final repsMode = recordsRepsAndWeight(block, slot);
  if (repsMode && input['legacyAggregate'] == true) {
    throw ArgumentError(
        'Verify the legacy aggregate and confirm the recorded sets.');
  }
  final rows = input['setInputs'] as List?;
  validateActivityInputSetCount(input);
  if (rows != null && !repsMode) {
    throw ArgumentError('Set entry requires a strength/reps activity');
  }
  final actual = ExerciseActual(
    slotId: slot.slotId,
    exerciseId: slot.exerciseId,
    mode: slot.mode,
    setResults: repsMode && rows != null
        ? [
            for (final row in rows)
              ExerciseSetActual(
                reps: parseActivityInteger(row['reps'] as String,
                    label: 'Set reps', minimum: 1, requiredValue: true)!,
                weight: parseActivityInteger(row['weight'] as String,
                    label: 'Set weight (lb)', minimum: 0, requiredValue: true)!,
              ),
          ]
        : null,
    sets: repsMode && rows == null ? number('sets', 'Sets', 1) : null,
    reps: repsMode && rows == null
        ? number('reps', 'Reps', 1, requiredValue: true)
        : null,
    weight: repsMode && rows == null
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
    WorkoutBlock block, ExerciseSlot slot, ExerciseActual? actual) {
  final prescribedSets =
      (slot.sets ?? 1) * (block is CircuitBlock ? block.rounds : 1);
  if (recordsRepsAndWeight(block, slot)) {
    if (actual == null) validateSetRowCount(prescribedSets);
    if (actual?.setResults != null) {
      validateSetRowCount(actual!.setResults!.length);
    }
  }
  return {
    if (recordsRepsAndWeight(block, slot) &&
        (actual == null || actual.setResults != null))
      'setInputs': actual?.setResults != null
          ? [
              for (final set in actual!.setResults!)
                {'reps': '${set.reps}', 'weight': '${set.weight}'}
            ]
          : [
              for (var i = 0; i < prescribedSets; i++)
                {
                  'reps': slot.reps?.toString() ?? '',
                  'weight': slot.weight?.toString() ?? ''
                }
            ],
    'sets': (actual == null ? slot.sets : actual.sets)?.toString() ?? '',
    'reps': (actual == null ? slot.reps : actual.reps)?.toString() ?? '',
    'weight': (actual == null ? slot.weight : actual.weight)?.toString() ?? '',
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
}
