import 'dart:io';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/free_climbing_preparer.dart';
import 'package:stage5/core/enums.dart';
import 'package:stage5/features/workouts/data/workout_instance_repository.dart';
import 'package:stage5/features/workouts/data/workout_template_repository.dart';
import 'package:stage5/features/workouts/domain/climbing.dart';
import 'package:stage5/features/workouts/domain/climbing_completion_input.dart';
import 'package:stage5/features/workouts/domain/climbing_video.dart';
import 'package:stage5/features/workouts/domain/workout_completion_draft.dart';
import 'package:stage5/features/workouts/domain/workout_instance.dart';
import 'package:stage5/features/workouts/domain/workout_template.dart';
import 'package:stage5/features/workouts/presentation/workout_providers.dart';

ExerciseSlot _slot(String id) => ExerciseSlot(
      slotId: id,
      exerciseId: 'climb-exercise',
      sortOrder: 0,
      mode: ExerciseMode.reps,
    );
ClimbingCircuitRow _row({
  String id = 'row-v',
  String grade = 'V2',
  int climbs = 3,
  int? attempts = 2,
  int? workSeconds,
  int? restSeconds,
  ClimbingGradingSystem system = ClimbingGradingSystem.vScale,
}) =>
    ClimbingCircuitRow(
      rowId: id,
      gradingSystem: system,
      grade: grade,
      climbs: climbs,
      maxAttemptsPerClimb: attempts,
      notes: 'Technique',
      workSeconds: workSeconds,
      restSeconds: restSeconds,
    );
ClimbingCircuitBlock _circuit(
        {List<ClimbingCircuitRow>? rows, String? videoUrl}) =>
    ClimbingCircuitBlock(
      blockId: 'circuit',
      sortOrder: 0,
      exercise: _slot('circuit-slot'),
      videoUrl: videoUrl,
      rows: rows ??
          [
            _row(),
            _row(
                id: 'row-yds',
                grade: '5.13a',
                system: ClimbingGradingSystem.yds)
          ],
    );
FreeClimbingBlock _free({String? videoUrl}) => FreeClimbingBlock(
      blockId: 'free',
      sortOrder: 1,
      slotId: 'free-slot',
      notes: 'Enjoy climbing',
      videoUrl: videoUrl,
    );

void main() {
  test('unlinked routes require a canonical stable result slot', () {
    final block = ClimbingRouteBlock(
      blockId: 'route',
      sortOrder: 0,
      slotId: 'result',
      grade: 'V3',
      gradingSystem: ClimbingGradingSystem.vScale,
      notes: 'Quiet feet',
      targetAttempts: 3,
    );
    expect(block.validate, returnsNormally);
    expect(block.hasExercise, isFalse);
    expect(block.route.exerciseId, climbingRouteExerciseId);
    expect(block.copyWithSortOrder(2).route.slotId, 'result');
    expect(
        () => ClimbingRouteBlock(
              blockId: 'missing',
              sortOrder: 0,
              grade: 'V3',
            ),
        throwsArgumentError);
    expect(
        () => ClimbingRouteBlock(
              blockId: 'mismatch',
              sortOrder: 0,
              grade: 'V3',
              slotId: 'different',
              route: _slot('result'),
            ),
        throwsArgumentError);
    for (final invalid in [
      block.route.copyWith(exerciseVersion: 2),
      block.route.copyWith(exerciseName: 'Wrong name'),
      block.route.copyWith(reps: 3),
      block.route.copyWith(mode: ExerciseMode.time),
    ]) {
      expect(
          ClimbingRouteBlock(
            blockId: 'route',
            sortOrder: 0,
            route: invalid,
            grade: 'V3',
            gradingSystem: ClimbingGradingSystem.vScale,
          ).validate,
          throwsArgumentError);
    }
  });

  test('standalone rest rows serialize without grades or fabricated climbs',
      () {
    const rest = ClimbingCircuitRow.rest(
        rowId: 'rest', durationSeconds: 20, notes: 'Recover');
    expect(rest.validate, returnsNormally);
    expect(rest.toMap(), {
      'rowId': 'rest',
      'type': 'rest',
      'durationSeconds': 20,
      'notes': 'Recover'
    });
    expect(ClimbingCircuitRow.fromMap(rest.toMap()).isRest, isTrue);
    for (final fields in [
      {'durationSeconds': 0},
      {'durationSeconds': -1},
      {'grade': 'V2'},
      {'climbs': 2},
      {'workSeconds': 5},
    ]) {
      expect(() => ClimbingCircuitRow.fromMap({...rest.toMap(), ...fields}),
          throwsA(anything));
    }
    final circuit = _circuit(rows: [
      _row(),
      for (var i = 1; i < 30; i++)
        ClimbingCircuitRow.rest(rowId: 'rest-$i', durationSeconds: 20),
    ]);
    expect(circuit.validate, returnsNormally);
    expect(
        _circuit(rows: [
          ...circuit.rows,
          const ClimbingCircuitRow.rest(rowId: 'extra', durationSeconds: 1)
        ]).validate,
        throwsArgumentError);
  });

  test(
      'large circuit results preserve every completion, RPE and exact note in bounded encoding',
      () {
    final rows = [
      for (final completed in [false, true])
        for (var rpe = 0; rpe <= 10; rpe++)
          ClimbingCircuitResultRow(
              rowId: 'row-$completed-$rpe',
              completed: completed,
              rpe: rpe == 0 ? null : rpe,
              notes: rpe == 0
                  ? null
                  : rpe == 1
                      ? ''
                      : 'line\n${'x' * 3995}'),
    ];
    final encoded = encodeCircuitResults(rows);
    final decoded =
        decodeCircuitResults(encoded, rows.map((r) => r.rowId).toList());
    expect(decoded.map((r) => r.toMap()), rows.map((r) => r.toMap()));
    for (final invalid in ['M1', 'L2', 'L0extra', 'L1${'x' * 4001}', 1, null]) {
      expect(() => decodeCircuitResults([invalid], ['row']),
          throwsFormatException);
    }
    expect(
        () => decodeCircuitResults(encoded, ['wrong']), throwsFormatException);
  });

  test('unlinked circuits keep canonical result slots and reject spoofed slots',
      () {
    final block = ClimbingCircuitBlock(
        blockId: 'grades-only', sortOrder: 0, slotId: 'result', rows: [_row()]);
    expect(block.validate, returnsNormally);
    expect(block.hasExercise, isFalse);
    expect(block.exercise.exerciseId, climbingCircuitExerciseId);
    expect(block.copyWithSortOrder(2).slots.single.slotId, 'result');
    expect(
        () => ClimbingCircuitBlock(
            blockId: 'missing', sortOrder: 0, rows: [_row()]),
        throwsArgumentError);
    expect(
        () => ClimbingCircuitBlock(
            blockId: 'conflict',
            sortOrder: 0,
            slotId: 'different',
            exercise: _slot('result'),
            rows: [_row()]),
        throwsArgumentError);
    for (final slot in [
      ExerciseSlot(
          slotId: 'result',
          exerciseId: climbingCircuitExerciseId,
          exerciseName: 'Wrong name',
          sortOrder: 0,
          mode: ExerciseMode.reps),
      ExerciseSlot(
          slotId: 'result',
          exerciseId: climbingCircuitExerciseId,
          exerciseName: 'Climbing Circuit',
          exerciseVersion: 2,
          sortOrder: 0,
          mode: ExerciseMode.reps),
      ExerciseSlot(
          slotId: 'result',
          exerciseId: climbingCircuitExerciseId,
          exerciseName: 'Climbing Circuit',
          sortOrder: 0,
          mode: ExerciseMode.reps,
          reps: 3),
    ]) {
      expect(
          ClimbingCircuitBlock(
              blockId: 'bad',
              sortOrder: 0,
              exercise: slot,
              rows: [_row()]).validate,
          throwsArgumentError);
    }
  });

  test('climbing countdown prescriptions are optional positive seconds', () {
    final legacy = _row().toMap();
    expect(legacy.containsKey('workSeconds'), isFalse);
    expect(legacy.containsKey('restSeconds'), isFalse);
    expect(ClimbingCircuitRow.fromMap(legacy).workSeconds, isNull);
    final row = _row(workSeconds: 30, restSeconds: 15);
    expect(row.validate, returnsNormally);
    expect(ClimbingCircuitRow.fromMap(row.toMap()).toMap(), row.toMap());
    for (final invalid in [0, -1]) {
      expect(_row(workSeconds: invalid).validate, throwsArgumentError);
      expect(_row(restSeconds: invalid).validate, throwsArgumentError);
      expect(
          FreeClimbingBlock(
                  blockId: 'free',
                  sortOrder: 0,
                  slotId: 'slot',
                  workSeconds: invalid)
              .validate,
          throwsArgumentError);
      expect(
          FreeClimbingBlock(
                  blockId: 'free',
                  sortOrder: 0,
                  slotId: 'slot',
                  restSeconds: invalid)
              .validate,
          throwsArgumentError);
    }
    final free = FreeClimbingBlock(
        blockId: 'free',
        sortOrder: 0,
        slotId: 'slot',
        workSeconds: 30,
        restSeconds: 15);
    expect(free.validate, returnsNormally);
    final copy = free.copyWithSortOrder(2);
    expect(copy.workSeconds, 30);
    expect(copy.restSeconds, 15);
  });
  test('optional drill URLs are canonical and validated for both block types',
      () {
    const canonical = 'https://www.youtube.com/watch?v=dQw4w9WgXcQ';
    expect(normalizeClimbingVideoUrl('https://youtu.be/dQw4w9WgXcQ?t=20'),
        canonical);
    expect(normalizeClimbingVideoUrl('https://example.test/drill.mp4#start'),
        'https://example.test/drill.mp4');
    expect(normalizeClimbingVideoUrl('  '), isNull);
    for (final value in [
      'javascript:alert(1)',
      'http://example.test/drill.mp4',
      'https://',
      'https://user:password@example.test/drill.mp4',
      'https://youtube.com/watch?v=invalid',
      'https://example.test/${'x' * maxClimbingVideoUrlLength}',
    ]) {
      expect(() => normalizeClimbingVideoUrl(value), throwsArgumentError);
    }
    for (final block in [
      _circuit(videoUrl: canonical),
      _free(videoUrl: canonical),
    ]) {
      expect(block.validate, returnsNormally);
      expect(block.copyWithSortOrder(3).videoUrl, canonical);
    }
    expect(_circuit(videoUrl: 'https://youtu.be/dQw4w9WgXcQ').validate,
        throwsArgumentError);
    expect(_free(videoUrl: 'not a URL').validate, throwsArgumentError);
  });
  test('canonical grades are explicitly ordered and rules use the same lists',
      () {
    expect(vScaleGrades.indexOf('V2'), lessThan(vScaleGrades.indexOf('V10')));
    expect(ydsGrades.indexOf('5.9'), lessThan(ydsGrades.indexOf('5.10a')));
    expect(ydsGrades.indexOf('5.13a'), lessThan(ydsGrades.indexOf('5.13d')));
    final rules = File('..\\firestore.rules').readAsStringSync();
    final gradeFunction = rules.substring(
      rules.indexOf('function climbingGrades()'),
      rules.indexOf('function validClimbingNote(data)'),
    );
    final ruleGrades = RegExp("'([^']+)'")
        .allMatches(gradeFunction)
        .map((m) => m.group(1))
        .where((g) => g != 'vScale' && g != 'yds')
        .toList();
    expect(ruleGrades, [...vScaleGrades, ...ydsGrades]);
    for (final system in ClimbingGradingSystem.values) {
      for (final grade in system.grades) {
        expect(() => validateClimbingGrade(system, grade), returnsNormally);
      }
    }
    for (final grade in ['Red', 'v2', 'V18', 'V2 ', '5.13', '5.13A']) {
      expect(() => validateClimbingGrade(ClimbingGradingSystem.vScale, grade),
          throwsArgumentError);
      expect(() => validateClimbingGrade(ClimbingGradingSystem.yds, grade),
          throwsArgumentError);
    }
    expect(() => parseGradingSystem('colors'), throwsFormatException);
  });

  test('circuit prescription validates grade, count, attempts and stable IDs',
      () {
    for (final row in [
      _row(id: ''),
      _row(id: 'bad/id'),
      _row(grade: 'Red'),
      _row(climbs: 0),
      _row(climbs: -1),
      _row(attempts: 0),
    ]) {
      expect(row.validate, throwsArgumentError);
    }
    expect(_row(attempts: null).validate, returnsNormally);
    expect(_circuit(rows: []).validate, throwsArgumentError);
    expect(_circuit(rows: [_row(), _row()]).validate, throwsArgumentError);
    expect(
        _circuit(rows: [for (var i = 0; i < 31; i++) _row(id: '$i')]).validate,
        throwsArgumentError);
    expect(ClimbingCircuitRow.fromMap(_row().toMap()).toMap(), _row().toMap());
  });

  test('rule grade patterns are equivalent to the canonical dropdown lists',
      () {
    final rules = File('..\\firestore.rules').readAsStringSync();
    final patterns = rules.substring(
      rules.indexOf('function climbingGradePatterns()'),
      rules.indexOf('function validClimbingCircuitRow('),
    );
    final candidates = {
      ...vScaleGrades,
      ...ydsGrades,
      'Red',
      'VB ',
      'vb',
      for (var i = 0; i < 25; i++) ...[
        'V$i',
        'v$i',
        'V${i}a',
        'V$i ',
        for (final suffix in ['', 'a', 'b', 'c', 'd', 'A', '+', 'e'])
          '5.$i$suffix',
      ],
    };
    for (final system in ClimbingGradingSystem.values) {
      final pattern =
          RegExp("'${system.name}': '([^']+)'").firstMatch(patterns)!.group(1)!;
      for (final grade in candidates) {
        expect(RegExp(pattern).hasMatch(grade), system.grades.contains(grade),
            reason: '${system.name}: $grade');
      }
    }
  });

  test('result manifests reject missing, reordered and substituted row IDs',
      () {
    final actual =
        climbingActualFromInput(_circuit(), initialClimbingInput(_circuit()));
    for (final manifest in [
      null,
      ['row-v'],
      ['row-yds', 'row-v'],
      ['row-v', 'other'],
    ]) {
      expect(
          () => ExerciseActual.fromMap(
                {...actual.toMap(), 'rowIds': manifest},
                slotId: actual.slotId,
              ),
          throwsFormatException);
    }
  });

  test('recovery snapshots are copied and must match pinned type and row order',
      () {
    final input = initialClimbingInput(_circuit());
    final stored = climbingInputForStorage(input);
    (input['circuitRows'] as List).first['completed'] = true;
    expect((stored['circuitRows'] as List).first['completed'], isFalse);
    expect(
        () => validateClimbingInputForBlock(
            _circuit(), initialClimbingInput(_free())),
        throwsFormatException);
    stored['circuitRows'] = (stored['circuitRows'] as List).reversed.toList();
    stored.remove('rowIds');
    expect(() => validateClimbingInputForBlock(_circuit(), stored),
        throwsFormatException);
  });

  test('circuit rows are immutable and use one of nine slots', () {
    final source = [_row()];
    final block = _circuit(rows: source);
    source.clear();
    expect(block.rows.length, 1);
    expect(() => block.rows.add(_row()), throwsUnsupportedError);
    final nineRows =
        _circuit(rows: [for (var i = 0; i < 9; i++) _row(id: '$i')]);
    expect(nineRows.slots.length, 1);
    final version = WorkoutTemplateVersion(
      versionNumber: 1,
      publishedAt: DateTime.utc(2026),
      blocks: [
        nineRows,
        for (var i = 1; i < 9; i++)
          FreeClimbingBlock(
              blockId: 'free-$i', sortOrder: i, slotId: 'slot-$i'),
      ],
    );
    expect(version.validate, returnsNormally);
    expect(version.exerciseSlots.length, 9);
  });

  test(
      'canonical single routes need no color; unchanged legacy grades retain color',
      () {
    final route = ClimbingRouteBlock(
      blockId: 'route',
      sortOrder: 0,
      route: _slot('route-slot'),
      grade: '5.13a',
      gradingSystem: ClimbingGradingSystem.yds,
    );
    expect(route.validate, returnsNormally);
    final legacy = ClimbingRouteBlock(
      blockId: 'legacy',
      sortOrder: 0,
      route: _slot('legacy-slot'),
      grade: 'gym 6b+',
      color: 'Purple',
    );
    expect(legacy.validate, returnsNormally);
    expect(legacy.copyWithSortOrder(2).color, 'Purple');
    expect(legacy.copyWithSortOrder(2).grade, 'gym 6b+');
    expect(
        () => ClimbingRouteBlock(
              blockId: 'bad',
              sortOrder: 0,
              route: _slot('bad'),
              grade: 'V2',
              color: 'Red',
              gradingSystem: ClimbingGradingSystem.vScale,
            ).validate(),
        throwsArgumentError);
  });

  test('reorder and edit preserve block, slot and row IDs', () {
    final notifier = WorkoutDraftNotifier();
    addTearDown(notifier.dispose);
    notifier.addBlock(_circuit());
    notifier.addBlock(_free());
    notifier.reorder(0, 2);
    final circuit = notifier.state.last as ClimbingCircuitBlock;
    expect(circuit.blockId, 'circuit');
    expect(circuit.exercise.slotId, 'circuit-slot');
    expect(circuit.rows.map((r) => r.rowId), ['row-v', 'row-yds']);
    notifier.updateBlockAt(1, circuit);
    expect(notifier.state.last.sortOrder, 1);
    expect((notifier.state.last as ClimbingCircuitBlock).rows, circuit.rows);
  });

  test('circuit actuals have only completion, note and RPE for each pinned row',
      () {
    final block = _circuit();
    final input = initialClimbingInput(block);
    final rows = input['circuitRows'] as List;
    (rows.first as Map)['completed'] = true;
    (rows.first as Map)['rpe'] = 8;
    (rows.first as Map)['notes'] = 'Good';
    final actual = climbingActualFromInput(block, input);
    expect(actual.attempts, isNull);
    expect(actual.circuitRows!.last.completed, isFalse);
    expect(
        ExerciseActual.fromMap(actual.toMap(), slotId: actual.slotId).toMap(),
        actual.toMap());
    (rows.first as Map)['rowId'] = 'other';
    expect(() => climbingActualFromInput(block, input), throwsArgumentError);
  });

  test('free result rows are optional and have no prescribed attempts', () {
    final block = _free();
    expect(climbingActualFromInput(block, initialClimbingInput(block)).freeRows,
        isEmpty);
    final input = initialClimbingInput(block)..['rpe'] = 6;
    input['freeRows'] = <Map<String, dynamic>>[
      {
        'rowId': 'actual-row',
        'gradingSystem': 'yds',
        'grade': '5.13a',
        'attempts': '2',
        'sent': true,
        'notes': 'Two clean climbs',
      }
    ];
    final actual = climbingActualFromInput(block, input);
    expect(actual.freeRows!.single.attempts, 2);
    expect(actual.freeRows!.single.sent, isTrue);
    expect(actual.freeRows!.single.climbs, isNull);
    expect(actual.rpe, 6);
    expect(
        ExerciseActual.fromMap(actual.toMap(), slotId: actual.slotId)
            .freeRows!
            .single
            .grade,
        '5.13a');
    ((input['freeRows'] as List).first
        as Map<String, dynamic>)['maxAttemptsPerClimb'] = 3;
    expect(() => climbingActualFromInput(block, input), throwsFormatException);
  });

  test('invalid free count is preserved in drafts and rejected on completion',
      () {
    final block = _free();
    for (final count in ['', 'zero', '0', '-1', '1.5']) {
      final input = initialClimbingInput(block)
        ..['freeRows'] = [
          {
            'rowId': 'actual-row',
            'gradingSystem': 'vScale',
            'grade': 'V2',
            'attempts': count,
            'sent': false,
            'notes': '',
          }
        ];
      expect(() => validateClimbingInput(input), returnsNormally);
      expect(() => climbingActualFromInput(block, input), throwsArgumentError);
    }
  });

  test('row and free-block RPE reject values outside 1–10', () {
    for (final rpe in [0, 11, -1]) {
      expect(
          () => ClimbingCircuitResultRow(rowId: 'r', completed: true, rpe: rpe)
              .validate(),
          throwsArgumentError);
      final input = initialClimbingInput(_free())..['rpe'] = rpe;
      expect(
          () => climbingActualFromInput(_free(), input), throwsArgumentError);
    }
    for (final rpe in [null, 1, 10]) {
      expect(
          () => ClimbingCircuitResultRow(rowId: 'r', completed: false, rpe: rpe)
              .validate(),
          returnsNormally);
    }
  });

  test(
      'local and server draft codecs preserve row IDs, grades and unfinished input',
      () {
    final freeInput = initialClimbingInput(_free())
      ..['freeRows'] = [
        {
          'rowId': 'free-result',
          'gradingSystem': 'yds',
          'grade': '5.13a',
          'attempts': '',
          'sent': false,
          'notes': 'Still climbing',
        }
      ];
    final draft = WorkoutCompletionDraft(
      instanceId: 'instance',
      athleteId: 'athlete',
      rpe: 5,
      durationMinutes: 40,
      revision: 1,
      clientId: 'client',
      updatedAt: DateTime.utc(2026),
      sourceRoute: '/athlete/workouts/instance',
      slotInputs: {
        'circuit-slot': initialClimbingInput(_circuit()),
        'free-slot': freeInput
      },
    );
    final storedInputs = {
      for (final entry in draft.slotInputs.entries)
        entry.key: climbingInputForStorage(entry.value),
    };
    expect(WorkoutCompletionDraft.fromMap(draft.toLocalMap()).slotInputs,
        storedInputs);
    expect(
        WorkoutCompletionDraft.fromMap(draft.toMap()).slotInputs, storedInputs);
    (freeInput['freeRows'] as List).first['grade'] = 'Purple';
    expect(() => WorkoutCompletionDraft.fromMap(draft.toMap()),
        throwsArgumentError);
  });

  group('repository climbing persistence', () {
    late FakeFirebaseFirestore firestore;
    late WorkoutTemplateRepository templates;
    late WorkoutInstanceRepository instances;
    setUp(() async {
      firestore = FakeFirebaseFirestore();
      templates = WorkoutTemplateRepository(firestore: firestore);
      instances = WorkoutInstanceRepository(
        firestore: firestore,
        prepareFreeClimbs: (data) => prepareFreeClimbsForTest(firestore, data),
      );
      await firestore
          .collection('exerciseTemplates')
          .doc('climb-exercise')
          .set({'createdBy': 'trainer'});
      await firestore.collection('workoutTemplates').doc('workout').set({
        'name': 'Climbing',
        'createdBy': 'trainer',
        'ownerId': 'trainer',
        'currentVersion': 0,
      });
      await templates
          .publishVersion(templateId: 'workout', userId: 'trainer', blocks: [
        _circuit(videoUrl: 'https://example.test/circuit-drill.mp4'),
        _free(videoUrl: 'https://example.test/free-drill.mp4'),
      ]);
      await firestore.collection('workoutInstances').doc('instance').set({
        'programId': 'program',
        'athleteId': 'athlete',
        'assignedBy': 'trainer',
        'workoutTemplateId': 'workout',
        'workoutTemplateVersion': 1,
        'scheduledDate': '2026-10-31',
        'status': 'scheduled',
        'actualsStorageFormat': 'slotResultsSubcollection',
        'actualSlotIds': <String>[],
      });
    });

    test(
        '30 mixed rows publish, recover, complete and retain shared free instructions',
        () async {
      final circuit = _circuit(rows: [
        _row(),
        for (var i = 1; i < 30; i++)
          ClimbingCircuitRow.rest(rowId: 'rest-$i', durationSeconds: 15),
      ]);
      final free = FreeClimbingBlock(
        blockId: 'free',
        sortOrder: 1,
        slotId: 'free-slot',
        exercise: _slot('free-slot'),
        videoUrl: _free().videoUrl,
      );
      await templates.publishVersion(
          templateId: 'workout', userId: 'trainer', blocks: [circuit, free]);
      final version = (await templates.getVersion('workout', 2))!;
      final loaded = version.blocks.first as ClimbingCircuitBlock;
      expect(loaded.rows.map((r) => r.toMap()),
          circuit.rows.map((r) => r.toMap()));
      expect((version.blocks.last as FreeClimbingBlock).hasExercise, isTrue);
      final blockRef = firestore.doc(
          'workoutTemplates/workout/workoutTemplateVersions/2/workoutBlocks/circuit');
      expect((await blockRef.collection('rowChecks').get()).docs.length, 6);
      final input = initialClimbingInput(loaded);
      final inputRows = input['circuitRows'] as List;
      for (var i = 0; i < inputRows.length; i++) {
        inputRows[i]['completed'] = i.isEven;
        inputRows[i]['notes'] = 'Note $i';
      }
      inputRows[0]['rpe'] = 8;
      final draft = WorkoutCompletionDraft(
        instanceId: 'instance',
        athleteId: 'athlete',
        rpe: 6,
        durationMinutes: 30,
        athleteNotes: null,
        currentStep: 0,
        slotInputs: {'circuit-slot': input},
        revision: 1,
        clientId: 'client',
        updatedAt: DateTime.utc(2026),
        sourceRoute: '/athlete/workouts/instance',
      );
      final recovered = WorkoutCompletionDraft.fromMap(draft.toLocalMap());
      expect(recovered.slotInputs['circuit-slot']!['circuitRows'], inputRows);
      expect(
          (draft.toMap()['slotInputs']['circuit-slot']['circuitRows'] as List)
              .last,
          '01Note 29');
      await firestore
          .doc('workoutInstances/instance')
          .update({'workoutTemplateVersion': 2});
      await instances.completeWorkout(
          instanceId: 'instance',
          athleteId: 'athlete',
          rpe: 6,
          durationMinutes: 30,
          actuals: [
            climbingActualFromInput(
                loaded, recovered.slotInputs['circuit-slot']!),
            climbingActualFromInput(free, initialClimbingInput(free)),
          ]);
      final detail = (await instances.getById('instance'))!;
      expect(
          detail.actualsBySlot['circuit-slot']!.circuitRows!
              .map((r) => r.toMap()),
          climbingActualFromInput(loaded, input)
              .circuitRows!
              .map((r) => r.toMap()));
      final stored = (await firestore
              .doc('workoutInstances/instance/slotResults/circuit-slot')
              .get())
          .data()!;
      expect((stored['circuitRows'] as List).last, '01Note 29');
    });

    test('unlinked routes publish, copy, complete and retain pinned history',
        () async {
      final route = ClimbingRouteBlock(
        blockId: 'route',
        sortOrder: 0,
        slotId: 'route-slot',
        grade: 'V4',
        gradingSystem: ClimbingGradingSystem.vScale,
        targetAttempts: 3,
        notes: 'Quiet feet',
      );
      await templates.publishVersion(
        templateId: 'workout',
        userId: 'trainer',
        blocks: [route],
      );
      final loaded = (await templates.getVersion('workout', 2))!.blocks.single
          as ClimbingRouteBlock;
      expect(loaded.hasExercise, isFalse);
      expect(loaded.notes, 'Quiet feet');
      expect(loaded.targetAttempts, 3);
      final copy = await templates.duplicateTemplate(
        sourceTemplateId: 'workout',
        userId: 'trainer',
      );
      final draft = WorkoutDraftNotifier();
      addTearDown(draft.dispose);
      draft.load(await templates.getLatestBlocks('workout'));
      await templates.publishVersion(
        templateId: copy,
        userId: 'trainer',
        blocks: draft.state,
      );
      final copied = (await templates.getVersion(copy, 1))!.blocks.single
          as ClimbingRouteBlock;
      expect(copied.hasExercise, isFalse);
      expect(copied.route.slotId, 'route-slot');
      expect(copied.notes, 'Quiet feet');
      await firestore.doc('workoutInstances/instance').update({
        'workoutTemplateVersion': 2,
      });
      await instances.completeWorkout(
        instanceId: 'instance',
        athleteId: 'athlete',
        rpe: 6,
        durationMinutes: 20,
        actuals: [
          ExerciseActual(
            slotId: 'route-slot',
            exerciseId: climbingRouteExerciseId,
            mode: ExerciseMode.reps,
            attempts: 2,
            sent: true,
          )
        ],
      );
      final completed = (await instances.getById('instance'))!;
      expect(completed.actualsBySlot['route-slot']!.attempts, 2);
      await templates.publishVersion(
        templateId: 'workout',
        userId: 'trainer',
        blocks: [
          ClimbingRouteBlock(
            blockId: 'route',
            sortOrder: 0,
            slotId: 'route-slot',
            grade: 'V5',
            gradingSystem: ClimbingGradingSystem.vScale,
          )
        ],
      );
      final pinned = (await templates.getVersion(
        'workout',
        completed.workoutTemplateVersion,
      ))!
          .blocks
          .single as ClimbingRouteBlock;
      expect(pinned.grade, 'V4');
      expect(pinned.notes, 'Quiet feet');
      expect(pinned.targetAttempts, 3);
    });

    test('linked free instruction ownership is checked before publishing',
        () async {
      await firestore
          .doc('exerciseTemplates/other')
          .set({'ownerId': 'someone-else', 'createdBy': 'someone-else'});
      final foreign = FreeClimbingBlock(
          blockId: 'free',
          sortOrder: 0,
          slotId: 'free-slot',
          exercise: _slot('free-slot').copyWith(exerciseId: 'other'));
      await expectLater(
          templates.publishVersion(
              templateId: 'workout', userId: 'trainer', blocks: [foreign]),
          throwsStateError);
      expect(
          (await firestore.doc('workoutTemplates/workout').get())
              .data()!['currentVersion'],
          1);
    });

    test(
        'unlinked timed circuits publish, copy and complete without an exercise',
        () async {
      await firestore
          .collection('exerciseTemplates')
          .doc('climb-exercise')
          .delete();
      final circuit = ClimbingCircuitBlock(
          blockId: 'circuit',
          sortOrder: 0,
          slotId: 'circuit-slot',
          rows: [_row(workSeconds: 30, restSeconds: 15)]);
      final free = FreeClimbingBlock(
          blockId: 'free',
          sortOrder: 1,
          slotId: 'free-slot',
          workSeconds: 60,
          restSeconds: 20);
      await templates.publishVersion(
          templateId: 'workout', userId: 'trainer', blocks: [circuit, free]);
      final version = (await templates.getVersion('workout', 2))!;
      final loaded = version.blocks.first as ClimbingCircuitBlock;
      expect(loaded.hasExercise, isFalse);
      expect(loaded.rows.single.workSeconds, 30);
      expect(loaded.rows.single.restSeconds, 15);
      expect((version.blocks.last as FreeClimbingBlock).workSeconds, 60);
      final duplicate = await templates.duplicateTemplate(
          sourceTemplateId: 'workout', userId: 'trainer');
      final draft = WorkoutDraftNotifier();
      addTearDown(draft.dispose);
      draft.load(await templates.getLatestBlocks('workout'));
      draft.reorder(0, 2);
      await templates.publishVersion(
          templateId: duplicate, userId: 'trainer', blocks: draft.state);
      final copied = (await templates.getVersion(duplicate, 1))!;
      expect((copied.blocks.first as FreeClimbingBlock).restSeconds, 20);
      expect((copied.blocks.last as ClimbingCircuitBlock).hasExercise, isFalse);
      expect((copied.blocks.last as ClimbingCircuitBlock).rows.single.toMap(),
          circuit.rows.single.toMap());
      expect(copied.blocks.last.slots.single.slotId, 'circuit-slot');
      await firestore.collection('workoutInstances').doc('instance').update({
        'workoutTemplateVersion': 2,
      });
      final input = initialClimbingInput(loaded);
      (input['circuitRows'] as List).first['completed'] = true;
      await instances.completeWorkout(
          instanceId: 'instance',
          athleteId: 'athlete',
          rpe: 6,
          durationMinutes: 20,
          actuals: [
            climbingActualFromInput(loaded, input),
            climbingActualFromInput(
                version.blocks.last, initialClimbingInput(version.blocks.last)),
          ]);
      final actual =
          (await instances.getById('instance'))!.actualsBySlot['circuit-slot']!;
      expect(actual.exerciseId, climbingCircuitExerciseId);
      expect(actual.circuitRows!.single.completed, isTrue);
      expect(actual.circuitRows!.single.toMap().containsKey('workSeconds'),
          isFalse);
      expect(
          (await templates.getVersion('workout', 2))!
              .blocks
              .first
              .slots
              .single
              .slotId,
          'circuit-slot');
    });

    test(
        '100 climbs complete and bounded progress uses summaries, not row reads',
        () async {
      final version = (await templates.getVersion('workout', 1))!;
      final input = initialClimbingInput(version.blocks.last)
        ..['freeRows'] = [
          for (var i = 0; i < 100; i++)
            {
              'rowId': 'r-$i',
              'gradingSystem': 'vScale',
              'grade': 'V${i % 4}',
              'attempts': '${i % 3 + 1}',
              'sent': i.isEven,
              'notes': 'Note $i'
            },
        ];
      await instances.completeWorkout(
          instanceId: 'instance',
          athleteId: 'athlete',
          rpe: 7,
          durationMinutes: 60,
          actuals: [
            climbingActualFromInput(version.blocks.first,
                initialClimbingInput(version.blocks.first)),
            climbingActualFromInput(version.blocks.last, input),
          ]);
      final detail = (await instances.getById('instance'))!;
      expect(detail.actualsBySlot['free-slot']!.freeRows, hasLength(100));
      expect(
          detail.actualsBySlot['free-slot']!.freeRows!.last.notes, 'Note 99');
      final ref = firestore
          .collection('workoutInstances')
          .doc('instance')
          .collection('slotResults')
          .doc('free-slot');
      expect((await ref.get()).data()!['gradeSummary'].length, lessThan(100));
      // Missing raw detail must not cause chart-summary reads to hydrate rows.
      await ref.collection('climbs').doc('r-0').delete();
      final chart = (await instances.getCompletedInRange(
              athleteId: 'athlete',
              start: DateTime.utc(2020),
              endExclusive: DateTime.utc(2035)))
          .single;
      Map<String, int> counts(List<FreeClimbingResultRow> rows) {
        final result = <String, int>{};
        for (final row in rows) {
          final key =
              '${row.gradingSystem}/${row.grade}/${row.sent}/${row.attempts}';
          result.update(key, (count) => count + 1, ifAbsent: () => 1);
        }
        return result;
      }

      expect(counts(chart.actualsBySlot['free-slot']!.freeRows!),
          counts(detail.actualsBySlot['free-slot']!.freeRows!));
      await expectLater(instances.getById('instance'), throwsFormatException);
    });

    test('failed preparation or changed draft never partially completes',
        () async {
      final version = (await templates.getVersion('workout', 1))!;
      final actuals = [
        for (final block in version.blocks)
          climbingActualFromInput(block, initialClimbingInput(block)),
      ];
      final draft = firestore
          .collection('workoutInstances')
          .doc('instance')
          .collection('completionDrafts')
          .doc('current');
      await draft.set({'revision': 1, 'clientId': 'tab'});
      for (final changeDraft in [false, true]) {
        final repository = WorkoutInstanceRepository(
            firestore: firestore,
            prepareFreeClimbs: (request) async {
              if (!changeDraft) throw StateError('Preparation failed');
              await prepareFreeClimbsForTest(firestore, request);
              await draft.update({'revision': 2});
            });
        await expectLater(
            repository.completeWorkout(
                instanceId: 'instance',
                athleteId: 'athlete',
                rpe: 7,
                durationMinutes: 60,
                actuals: actuals),
            throwsStateError);
        expect(
            (await firestore
                    .collection('workoutInstances')
                    .doc('instance')
                    .get())
                .data()!['status'],
            'scheduled');
        expect((await draft.get()).exists, isTrue);
      }
    });

    test('duplicate draft and republish retain both immutable drill videos',
        () async {
      final source = await templates.getLatestBlocks('workout');
      final duplicate = await templates.duplicateTemplate(
          sourceTemplateId: 'workout', userId: 'trainer');
      final draft = WorkoutDraftNotifier();
      addTearDown(draft.dispose);
      draft.load(source);
      draft.reorder(0, 2);
      await templates.publishVersion(
          templateId: duplicate, userId: 'trainer', blocks: draft.state);
      final copied = (await templates.getVersion(duplicate, 1))!;
      expect(copied.blocks.map((b) => b.videoUrl), [
        'https://example.test/free-drill.mp4',
        'https://example.test/circuit-drill.mp4',
      ]);
      expect((await templates.getVersion('workout', 1))!.blocks.first.videoUrl,
          'https://example.test/circuit-drill.mp4');
    });

    test('publish, decode and complete both blocks with immutable history',
        () async {
      final version = (await templates.getVersion('workout', 1))!;
      expect((version.blocks.first as ClimbingCircuitBlock).rows.last.grade,
          '5.13a');
      expect(version.blocks.last, isA<FreeClimbingBlock>());
      expect(version.blocks.first.videoUrl,
          'https://example.test/circuit-drill.mp4');
      expect(
          version.blocks.last.videoUrl, 'https://example.test/free-drill.mp4');
      final before = (await firestore
              .collection('workoutTemplates')
              .doc('workout')
              .collection('workoutTemplateVersions')
              .doc('1')
              .get())
          .data();
      final input = initialClimbingInput(version.blocks.first);
      (input['circuitRows'] as List).first['completed'] = true;
      (input['circuitRows'] as List).first['rpe'] = 7;
      await instances.completeWorkout(
        instanceId: 'instance',
        athleteId: 'athlete',
        rpe: 6,
        durationMinutes: 45,
        actuals: [
          climbingActualFromInput(version.blocks.first, input),
          climbingActualFromInput(
              version.blocks.last, initialClimbingInput(version.blocks.last)),
        ],
      );
      final completed = (await instances.getById('instance'))!;
      expect(completed.isCompleted, isTrue);
      expect(
          completed.actualsBySlot['circuit-slot']!.circuitRows!.first.rpe, 7);
      expect(completed.actualsBySlot['free-slot']!.freeRows, isEmpty);
      expect(
          (await firestore
                  .collection('workoutTemplates')
                  .doc('workout')
                  .collection('workoutTemplateVersions')
                  .doc('1')
                  .get())
              .data(),
          before);
      await templates
          .publishVersion(templateId: 'workout', userId: 'trainer', blocks: [
        _circuit(rows: [_row(grade: 'V5')]),
        _free(),
      ]);
      expect(
          (await templates.getVersion(
                  'workout', completed.workoutTemplateVersion))!
              .blocks
              .first,
          isA<ClimbingCircuitBlock>());
      expect(
          ((await templates.getVersion('workout', 1))!.blocks.first
                  as ClimbingCircuitBlock)
              .rows
              .first
              .grade,
          'V2');
      final pinned = (await templates.getVersion(
          'workout', completed.workoutTemplateVersion))!;
      expect(pinned.blocks.first.videoUrl,
          'https://example.test/circuit-drill.mp4');
      expect(
          pinned.blocks.last.videoUrl, 'https://example.test/free-drill.mp4');
      expect((await templates.getVersion('workout', 2))!.blocks.first.videoUrl,
          isNull);
    });

    test(
        'ownership, wrong row IDs, missing rows and extra actuals cannot complete',
        () async {
      final validFree =
          climbingActualFromInput(_free(), initialClimbingInput(_free()));
      final validCircuit =
          climbingActualFromInput(_circuit(), initialClimbingInput(_circuit()));
      await expectLater(
          instances.completeWorkout(
            instanceId: 'instance',
            athleteId: 'stranger',
            rpe: 5,
            durationMinutes: 20,
            actuals: [validCircuit, validFree],
          ),
          throwsStateError);
      for (final actuals in [
        [validFree],
        [validCircuit],
        [validCircuit, validFree, validFree],
        [
          ExerciseActual(
              slotId: 'circuit-slot',
              exerciseId: 'climb-exercise',
              mode: ExerciseMode.reps,
              attempts: 2),
          validFree
        ],
      ]) {
        await expectLater(
            instances.completeWorkout(
              instanceId: 'instance',
              athleteId: 'athlete',
              rpe: 5,
              durationMinutes: 20,
              actuals: actuals,
            ),
            throwsArgumentError);
      }
      expect((await instances.getById('instance'))!.isScheduled, isTrue);
    });

    test(
        'legacy arbitrary grade and color round trip unchanged alongside canonical routes',
        () async {
      await templates
          .publishVersion(templateId: 'workout', userId: 'trainer', blocks: [
        ClimbingRouteBlock(
            blockId: 'legacy',
            sortOrder: 0,
            route: _slot('legacy-slot'),
            grade: 'gym 6b+',
            color: 'Purple'),
        ClimbingRouteBlock(
            blockId: 'new',
            sortOrder: 1,
            route: _slot('new-slot'),
            grade: 'V2',
            gradingSystem: ClimbingGradingSystem.vScale),
      ]);
      final version = (await templates.getVersion('workout', 2))!;
      expect((version.blocks.first as ClimbingRouteBlock).grade, 'gym 6b+');
      expect((version.blocks.first as ClimbingRouteBlock).color, 'Purple');
      expect((version.blocks.last as ClimbingRouteBlock).gradingSystem,
          ClimbingGradingSystem.vScale);
    });
  });
}
