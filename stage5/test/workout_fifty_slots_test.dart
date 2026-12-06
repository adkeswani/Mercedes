import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stage5/core/enums.dart';
import 'package:stage5/features/workouts/data/workout_completion_draft_repository.dart';
import 'package:stage5/features/workouts/data/workout_draft_local_store_contract.dart';
import 'package:stage5/features/workouts/data/workout_instance_repository.dart';
import 'package:stage5/features/workouts/data/workout_template_repository.dart';
import 'package:stage5/features/workouts/data/workout_validation_snapshot.dart';
import 'package:stage5/features/workouts/domain/climbing.dart';
import 'package:stage5/features/workouts/domain/climbing_completion_input.dart';
import 'package:stage5/features/workouts/domain/workout_completion_draft.dart';
import 'package:stage5/features/workouts/domain/workout_instance.dart';
import 'package:stage5/features/workouts/domain/workout_template.dart';

class _LocalStore implements WorkoutDraftLocalStore {
  WorkoutCompletionDraft? value;
  @override
  Future<WorkoutCompletionDraft?> read(String instanceId) async => value;
  @override
  Future<void> write(WorkoutCompletionDraft draft) async => value = draft;
  @override
  Future<void> delete(String instanceId, {int? throughEpoch}) async {
    if (throughEpoch == null || (value?.draftEpoch ?? 0) <= throughEpoch) {
      value = null;
    }
  }
}

void main() {
  late FakeFirebaseFirestore firestore;
  late WorkoutTemplateRepository templates;
  late String templateId;

  List<WorkoutBlock> blocks(int count) => [
        for (var index = 0; index < count; index++)
          StandardExerciseBlock(
            blockId: 'block-$index',
            sortOrder: index,
            exercise: ExerciseSlot(
              slotId: 'slot-$index',
              exerciseId: 'exercise',
              sortOrder: 0,
              mode: ExerciseMode.reps,
            ),
          ),
      ];

  setUp(() async {
    firestore = FakeFirebaseFirestore();
    templates = WorkoutTemplateRepository(firestore: firestore);
    final exercise = firestore.collection('exerciseTemplates').doc('exercise');
    await exercise.set({'ownerId': 'owner', 'currentVersion': 1});
    await exercise
        .collection('exerciseVersions')
        .doc('1')
        .set({'versionNumber': 1});
    templateId = await templates.create(
      name: 'Fifty exercises',
      workoutType: WorkoutType.fullBody,
      userId: 'owner',
    );
  });

  Future<void> seedInstance() async {
    await templates.publishVersion(
      templateId: templateId,
      userId: 'owner',
      blocks: blocks(50),
    );
    await firestore.collection('workoutInstances').doc('instance').set({
      'athleteId': 'athlete',
      'status': 'scheduled',
      'workoutTemplateId': templateId,
      'workoutTemplateVersion': 1,
      'actualsStorageFormat': 'slotResultsSubcollection',
      'actualSlotIds': <String>[],
    });
  }

  List<ExerciseActual> actuals() => [
        for (var index = 0; index < 50; index++)
          ExerciseActual(
            slotId: 'slot-$index',
            exerciseId: 'exercise',
            mode: ExerciseMode.reps,
            reps: index + 1,
            weight: 0,
          ),
      ];

  test('publishes, copies and reads fifty standard blocks; rejects fifty-one',
      () async {
    await templates.publishVersion(
      templateId: templateId,
      userId: 'owner',
      blocks: blocks(50),
    );
    final version = (await templates.getVersion(templateId, 1))!;
    expect(version.blocks, hasLength(50));
    expect(version.exerciseSlots.last.slotId, 'slot-49');
    final versionRef = firestore
        .collection('workoutTemplates')
        .doc(templateId)
        .collection('workoutTemplateVersions')
        .doc('1');
    expect(
      (await versionRef.collection('validationChecks').doc('ready-49').get())
          .exists,
      isTrue,
    );
    final copy = await templates.duplicateTemplate(
      sourceTemplateId: templateId,
      userId: 'owner',
    );
    await templates.publishVersion(
      templateId: copy,
      userId: 'owner',
      blocks: version.blocks,
    );
    expect((await templates.getVersion(copy, 1))!.exerciseSlots, hasLength(50));
    await expectLater(
      templates.publishVersion(
        templateId: templateId,
        userId: 'owner',
        blocks: blocks(51),
      ),
      throwsArgumentError,
    );
    expect((await templates.getById(templateId))!.currentVersion, 1);
  });

  test('saves and restores fifty draft inputs from an immutable generation',
      () async {
    await seedInstance();
    final store = _LocalStore();
    final drafts = WorkoutCompletionDraftRepository(
      firestore: firestore,
      localStore: store,
    );
    final value = WorkoutCompletionDraft(
      instanceId: 'instance',
      athleteId: 'athlete',
      rpe: 6,
      durationMinutes: 45,
      revision: 1,
      clientId: 'client',
      updatedAt: DateTime.utc(2026),
      sourceRoute: '/athlete/workouts/instance',
      currentStep: 49,
      slotInputs: {
        for (var i = 0; i < 50; i++) 'slot-$i': {'reps': '$i', 'weight': '0'},
      },
    );
    expect((await drafts.save(value)).status, WorkoutDraftSaveStatus.saved);
    store.value = null;
    final fresh = WorkoutCompletionDraftRepository(
      firestore: firestore,
      localStore: store,
    );
    final restored = await fresh.load(
      instanceId: 'instance',
      athleteId: 'athlete',
      currentClientId: 'client',
    );
    expect(restored.draft!.slotInputs, value.slotInputs);
    expect(restored.draft!.currentStep, 49);
    await expectLater(
      drafts.save(
        value.copyWith(
          revision: 2,
          slotInputs: {
            ...value.slotInputs,
            'slot-50': {'reps': '1'},
          },
        ),
      ),
      throwsFormatException,
    );
  });

  test('completes fifty slots and rejects a missing or mismatched last slot',
      () async {
    await seedInstance();
    final instances = WorkoutInstanceRepository(firestore: firestore);
    Future<void> complete(List<ExerciseActual> values) =>
        instances.completeWorkout(
          instanceId: 'instance',
          athleteId: 'athlete',
          rpe: 6,
          durationMinutes: 45,
          actuals: values,
        );
    await expectLater(complete(actuals()..removeLast()), throwsArgumentError);
    final wrong = actuals()
      ..removeLast()
      ..add(
        ExerciseActual(
          slotId: 'slot-49',
          exerciseId: 'wrong',
          mode: ExerciseMode.reps,
          reps: 1,
          weight: 0,
        ),
      );
    await expectLater(complete(wrong), throwsStateError);
    await expectLater(
      complete(
        actuals()
          ..add(
            ExerciseActual(
              slotId: 'slot-50',
              exerciseId: 'exercise',
              mode: ExerciseMode.reps,
              reps: 1,
              weight: 0,
            ),
          ),
      ),
      throwsStateError,
    );
    await complete(actuals());
    final loaded = (await instances.getById('instance'))!;
    expect(loaded.status, WorkoutInstanceStatus.completed);
    expect(loaded.actualsBySlot, hasLength(50));
    expect(loaded.actualsBySlot['slot-49']!.reps, 50);
    expect(
      await instances.migrateLegacyActualsToSlotIds(
        instanceId: 'instance',
        athleteId: 'athlete',
      ),
      0,
    );
  });

  test('restores fifty climbing inputs, preserving per-climb draft text',
      () async {
    final climbingBlocks = <WorkoutBlock>[
      for (var index = 0; index < 49; index++)
        ClimbingCircuitBlock(
          blockId: 'block-$index',
          sortOrder: index,
          slotId: 'slot-$index',
          rows: [
            const ClimbingCircuitRow(
              rowId: 'row',
              gradingSystem: ClimbingGradingSystem.vScale,
              grade: 'V2',
              climbs: 1,
            ),
          ],
        ),
      FreeClimbingBlock(blockId: 'block-49', sortOrder: 49, slotId: 'slot-49'),
    ];
    await templates.publishVersion(
      templateId: templateId,
      userId: 'owner',
      blocks: climbingBlocks,
    );
    await firestore.collection('workoutInstances').doc('instance').set({
      'athleteId': 'athlete',
      'status': 'scheduled',
      'workoutTemplateId': templateId,
      'workoutTemplateVersion': 1,
    });
    final inputs = {
      for (final block in climbingBlocks)
        block.slots.single.slotId: initialClimbingInput(block),
    };
    inputs['slot-49']!['freeRows'] = [
      for (var i = 0; i < 20; i++)
        {
          'rowId': 'climb-$i',
          'gradingSystem': 'vScale',
          'grade': 'V2',
          'attempts': i == 19 ? '' : '1',
          'sent': false,
          'notes': '',
        },
    ];
    final value = WorkoutCompletionDraft(
      instanceId: 'instance',
      athleteId: 'athlete',
      rpe: 6,
      durationMinutes: 45,
      revision: 1,
      clientId: 'client',
      updatedAt: DateTime.utc(2026),
      sourceRoute: '/athlete/workouts/instance',
      currentStep: 49,
      slotInputs: inputs,
    );
    final store = _LocalStore();
    final drafts = WorkoutCompletionDraftRepository(
      firestore: firestore,
      localStore: store,
    );
    expect((await drafts.save(value)).status, WorkoutDraftSaveStatus.saved);
    store.value = null;
    final restored = await WorkoutCompletionDraftRepository(
      firestore: firestore,
      localStore: store,
    ).load(
      instanceId: 'instance',
      athleteId: 'athlete',
      currentClientId: 'client',
    );
    expect(restored.draft!.slotInputs, hasLength(50));
    expect(
      restored.draft!.slotInputs['slot-48']!['circuitRows'],
      value.slotInputs['slot-48']!['circuitRows'],
    );
    expect(
      restored.draft!.slotInputs['slot-49']!['freeRows'],
      value.slotInputs['slot-49']!['freeRows'],
    );
    final instance = firestore.collection('workoutInstances').doc('instance');
    final snapshotId =
        (await instance.collection('completionDrafts').doc('current').get())
            .data()!['inputSnapshotId'] as String;
    final child = instance
        .collection('validationSnapshots')
        .doc(snapshotId)
        .collection('inputs')
        .doc('slot-49');
    expect((await child.collection('rowChecks').get()).docs, hasLength(20));
    await child.collection('climbs').doc('climb-19').update({'order': 18});
    await expectLater(
      WorkoutValidationSnapshot(firestore).read(instance, snapshotId),
      throwsStateError,
    );
    await child.collection('climbs').doc('climb-19').delete();
    await expectLater(
      WorkoutValidationSnapshot(firestore).read(instance, snapshotId),
      throwsStateError,
    );
  });

  test('publishes fifty slots inside one circuit block', () async {
    final circuit = CircuitBlock(
      blockId: 'circuit',
      sortOrder: 0,
      rounds: 2,
      slots: [
        for (var i = 0; i < 50; i++)
          (blocks(50)[i] as StandardExerciseBlock)
              .exercise
              .copyWith(sortOrder: i),
      ],
    );
    await templates.publishVersion(
      templateId: templateId,
      userId: 'owner',
      blocks: [circuit],
    );
    final version = (await templates.getVersion(templateId, 1))!;
    expect(version.blocks, hasLength(1));
    expect(version.blocks.single.slots, hasLength(50));
    expect(version.exerciseSlots.last.sortOrder, 49);
  });
}
