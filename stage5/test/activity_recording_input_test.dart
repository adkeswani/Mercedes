import 'package:flutter_test/flutter_test.dart';
import 'package:stage5/core/enums.dart';
import 'package:stage5/features/workouts/domain/activity_recording_input.dart';
import 'package:stage5/features/workouts/domain/workout_block.dart';
import 'package:stage5/features/workouts/domain/workout_instance.dart';

void main() {
  test(
      '50 prescriptions and recorded rows pass; 51 and huge legacy fail safely',
      () {
    final slot = ExerciseSlot(
        exerciseId: 'bench',
        sortOrder: 0,
        mode: ExerciseMode.reps,
        sets: 50,
        reps: 8,
        weight: 0);
    final block =
        StandardExerciseBlock(blockId: 'b', sortOrder: 0, exercise: slot);
    slot.validate();
    final input = initialActivityInput(block, slot, null);
    expect(input['setInputs'], hasLength(50));
    final actual = activityActualFromInput(block, slot, input);
    actual.validate();
    expect(
        ExerciseSetActual.decode(ExerciseSetActual.encode(actual.setResults!)),
        hasLength(50));
    expect(decodeActivityInput(encodeActivityInput(input))['setInputs'],
        hasLength(50));
    expect(activityIntegerError('50', label: 'Sets', minimum: 1, maximum: 50),
        isNull);
    expect(activityIntegerError('51', label: 'Sets', minimum: 1, maximum: 50),
        contains('50'));
    for (final count in [51, 1000000000]) {
      final oversized = slot.copyWith(sets: count);
      expect(oversized.validate, throwsArgumentError);
      expect(
          () => initialActivityInput(block, oversized, null),
          throwsA(isA<FormatException>().having((e) => e.message,
              'actionable message', contains('Ask the trainer'))));
      final legacy = ExerciseActual(
          exerciseId: 'bench',
          mode: ExerciseMode.reps,
          sets: count,
          reps: 8,
          weight: 0);
      legacy.validateForBlock(block, slot: oversized);
      expect(
          initialActivityInput(block, oversized, legacy)['setInputs'], isNull);
      expect(ExerciseActual.fromMap(legacy.toMap(), slotId: slot.slotId).sets,
          count);
    }
    final oversizedRows = {
      'setInputs': List.generate(51, (_) => {'reps': '8', 'weight': '0'})
    };
    expect(() => activityActualFromInput(block, slot, oversizedRows),
        throwsFormatException);
    expect(() => encodeActivityInput(oversizedRows), throwsFormatException);
    expect(
        () => decodeActivityInput(
            {'setInputs': List.filled(51, '8:0').join('|')}),
        throwsFormatException);
    expect(
        () => ExerciseSetActual.encode(
            List.filled(51, const ExerciseSetActual(reps: 8, weight: 0))),
        throwsFormatException);
    expect(() => ExerciseSetActual.decode(List.filled(51, '8:0').join('|')),
        throwsFormatException);
    expect(
        () => ExerciseActual(
                exerciseId: 'bench',
                mode: ExerciseMode.reps,
                setResults: List.filled(
                    51, const ExerciseSetActual(reps: 8, weight: 0)))
            .validate(),
        throwsFormatException);
  });

  ExerciseSlot slot({int? reps, int? weight}) => ExerciseSlot(
      exerciseId: 'bench',
      slotId: 'bench-slot',
      sortOrder: 0,
      mode: ExerciseMode.reps,
      reps: reps,
      weight: weight);

  test(
      'requires whole reps and weight but permits explicit zeros and absent sets',
      () {
    final activity = slot();
    final block =
        StandardExerciseBlock(blockId: 'b', sortOrder: 0, exercise: activity);
    final actual =
        activityActualFromInput(block, activity, {'reps': '8', 'weight': '0'});
    expect(actual.reps, 8);
    expect(actual.weight, 0);
    expect(actual.sets, isNull);
    expect(
        activityActualFromInput(block, activity, {'reps': '0', 'weight': '0'})
            .reps,
        0);
    for (final invalid in ['', '-1', '8-12', '2.5', 'eight']) {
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
    expect(
        activityActualFromInput(block, activity, input)
            .setResults!
            .single
            .weight,
        50);
    expect(
        () => activityActualFromInput(block, activity, {
              ...input,
              'setInputs': [
                {'reps': '8', 'weight': ''}
              ]
            }),
        throwsFormatException);
    expect(activity.copyWith(clearReps: true, clearWeight: true).reps, isNull);
    expect(
        activity.copyWith(clearReps: true, clearWeight: true).weight, isNull);
  });

  test('prescribed sets seed separate editable rows inside circuits', () {
    final activity = slot(reps: 8, weight: 50).copyWith(sets: 3);
    final block = CircuitBlock(
        blockId: 'c',
        sortOrder: 0,
        slots: [activity],
        rounds: 3,
        restBetweenRoundsSeconds: 0);
    final input = initialActivityInput(block, activity, null);
    expect(input['setInputs'], hasLength(9));
    expect(input['setInputs'], everyElement({'reps': '8', 'weight': '50'}));
    input['setInputs'] = [
      {'reps': '8', 'weight': '50'},
      {'reps': '6', 'weight': '55'},
    ];
    final actual = activityActualFromInput(block, activity, input);
    expect(actual.setResults!.map((set) => set.reps), [8, 6]);
    expect(actual.setResults!.map((set) => set.weight), [50, 55]);
    expect(actual.reps, isNull);
    expect(actual.sets, isNull);
    final restored =
        ExerciseActual.fromMap(actual.toMap(), slotId: activity.slotId);
    expect(restored.recordedSetSummary, contains('Set 2: 6 reps / 55 lb'));
    for (final invalid in [
      '-1:50',
      '8:50|6:-1',
      '8:50|-1:55',
      '8:50|6:2.5',
      '8:50\n',
      ''
    ]) {
      expect(
          () => ExerciseActual.fromMap(
              {...actual.toMap(), 'setResults': invalid},
              slotId: activity.slotId),
          throwsFormatException);
    }
    expect(() => activityActualFromInput(block, activity, {'setInputs': []}),
        throwsArgumentError);
    expect(
        () => activityActualFromInput(block, activity, {
              'setInputs': [
                {'reps': '8', 'weight': '50'},
                {'reps': '', 'weight': '55'}
              ]
            }),
        throwsFormatException);
    expect(
        () => ExerciseActual(
                exerciseId: 'bench',
                mode: ExerciseMode.reps,
                setResults: actual.setResults,
                reps: 8)
            .validate(),
        throwsArgumentError);
  });

  test('zero-rep sets round-trip without converting blank drafts to zero', () {
    final activity = slot();
    final block =
        StandardExerciseBlock(blockId: 'b', sortOrder: 0, exercise: activity);
    final blank = initialActivityInput(block, activity, null);
    expect(blank['setInputs'], [
      {'reps': '', 'weight': ''}
    ]);
    final input = {
      'setInputs': [
        {'reps': '0', 'weight': '50'},
        {'reps': '', 'weight': 'invalid'},
      ]
    };
    expect(decodeActivityInput(encodeActivityInput(input))['setInputs'],
        input['setInputs']);
    expect(() => activityActualFromInput(block, activity, input),
        throwsFormatException);
    input['setInputs']![1] = {'reps': '0', 'weight': '0'};
    final actual = activityActualFromInput(block, activity, input);
    expect(actual.toMap()['setResults'], '0:50|0:0');
    final restored =
        ExerciseActual.fromMap(actual.toMap(), slotId: activity.slotId);
    expect(restored.setResults!.map((set) => set.reps), [0, 0]);
    for (final encoded in ['00:50', ':50', '0:', '0:50|-1:0']) {
      expect(() => ExerciseSetActual.decode(encoded), throwsFormatException);
    }
    expect(const ExerciseSetActual(reps: -1, weight: 0).validate,
        throwsArgumentError);
  });

  test('circuit defaults one set per round and bounds the expanded total', () {
    final activity = slot(reps: 8, weight: 0);
    CircuitBlock circuit(int rounds) => CircuitBlock(
        blockId: 'c',
        sortOrder: 0,
        slots: [activity],
        rounds: rounds,
        restBetweenRoundsSeconds: 0);
    expect(initialActivityInput(circuit(3), activity, null)['setInputs'],
        hasLength(3));
    expect(initialActivityInput(circuit(50), activity, null)['setInputs'],
        hasLength(50));
    for (final rounds in [51, 1000000000]) {
      expect(() => initialActivityInput(circuit(rounds), activity, null),
          throwsFormatException);
    }
    final threeSets = activity.copyWith(sets: 3);
    expect(() => initialActivityInput(circuit(17), threeSets, null),
        throwsFormatException);
    final actual = ExerciseActual(
        exerciseId: activity.exerciseId,
        mode: activity.mode,
        setResults: [const ExerciseSetActual(reps: 6, weight: 5)]);
    expect(initialActivityInput(circuit(3), threeSets, actual)['setInputs'], [
      {'reps': '6', 'weight': '5'}
    ]);
  });

  test('legacy aggregates are retained, never expanded into fabricated sets',
      () {
    final activity = slot();
    final block =
        StandardExerciseBlock(blockId: 'b', sortOrder: 0, exercise: activity);
    final legacy = ExerciseActual.fromMap({
      'exerciseId': 'bench',
      'mode': 'reps',
      'sets': 3,
      'reps': 8,
      'weight': 50,
    }, slotId: activity.slotId);
    legacy.validateForBlock(block);
    expect(legacy.setResults, isNull);
    expect(initialActivityInput(block, activity, legacy)['setInputs'], isNull);
    expect(legacy.recordedSetSummary,
        contains('individual sets were not recorded'));
    expect(legacy.recordedSetSummary, startsWith('Recorded together'));
    expect(
        ExerciseActual(
                exerciseId: activity.exerciseId,
                mode: ExerciseMode.reps,
                reps: 8)
            .recordedSetSummary,
        isNot(contains('null')));
    final restoredDraft = {
      'legacyAggregate': true,
      'setInputs': [
        {'reps': '8', 'weight': '50'}
      ],
    };
    expect(() => activityActualFromInput(block, activity, restoredDraft),
        throwsArgumentError);
    expect(
        activityActualFromInput(block, activity, {
          ...restoredDraft,
          'legacyAggregate': false,
        }).setResults,
        hasLength(1));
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
    expect(
        () => activityActualFromInput(block, timed, {
              'setInputs': [
                {'reps': '8', 'weight': '50'}
              ],
            }),
        throwsArgumentError);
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
