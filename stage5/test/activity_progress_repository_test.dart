import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stage5/core/enums.dart';
import 'package:stage5/features/progress/data/activity_progress_repository.dart';
import 'package:stage5/features/progress/domain/climbing_progress.dart';
import 'package:stage5/features/programs/data/program_repository.dart';
import 'package:stage5/features/programs/domain/program.dart';
import 'package:stage5/features/workouts/data/workout_instance_repository.dart';
import 'package:stage5/features/workouts/data/workout_template_repository.dart';
import 'package:stage5/features/workouts/domain/workout_template.dart';

class _Templates extends WorkoutTemplateRepository {
  _Templates(FakeFirebaseFirestore db) : super(firestore: db);
  final calls = <int>[];
  bool missing = false;
  @override
  Future<WorkoutTemplateVersion?> getVersion(String id, int version) async {
    calls.add(version);
    return missing
        ? null
        : WorkoutTemplateVersion(
            versionNumber: version,
            publishedAt: DateTime(2026),
            blocks: [
              StandardExerciseBlock(
                  blockId: 'b',
                  sortOrder: 0,
                  exercise: ExerciseSlot(
                    exerciseId: 'instructions',
                    slotId: 'activity',
                    sortOrder: 0,
                    exerciseName: 'Press',
                    mode: ExerciseMode.reps,
                  )),
            ],
          );
  }
}

void main() {
  for (final system in [true, false]) {
    test(
        'individual grouping checks the marker and distinguishes name collisions: system=$system',
        () async {
      final db = FakeFirebaseFirestore();
      final programs = ProgramRepository(firestore: db);
      final individualId = Program.individualWorkoutsId('athlete');
      if (system) {
        await programs.ensureIndividualWorkouts('athlete');
      } else {
        await db.collection('programs').doc(individualId).set({
          'name': 'Individual workouts',
          'ownerId': 'athlete',
          'type': 'personal',
          'currentVersion': 0,
        });
      }
      final ordinaryId = await programs.create(
        name: 'Individual workouts',
        type: ProgramType.personal,
        userId: 'athlete',
      );
      final date = Timestamp.fromDate(DateTime(2026, 11, 6));
      for (final id in [individualId, ordinaryId]) {
        await db.collection('workoutInstances').doc(id).set({
          'programId': id,
          'programVersion': id == individualId ? 0 : 1,
          'athleteId': 'athlete',
          'assignedBy': 'athlete',
          'workoutTemplateId': 'template',
          'workoutTemplateVersion': 1,
          'scheduledDate': '2026-11-06',
          'status': 'completed',
          'workoutType': 'fullBody',
          'assignedAt': date,
          'completedAt': date,
          'createdAt': date,
          'updatedAt': date,
          'actualsBySlot': {
            'activity': {
              'slotId': 'activity',
              'exerciseId': 'instructions',
              'mode': 'reps',
              'reps': 8,
              'weight': 0,
            },
          },
        });
      }
      final report = await ActivityProgressRepository(
        instances: WorkoutInstanceRepository(firestore: db),
        templates: _Templates(db),
        programs: programs,
      ).load(
        athleteId: 'athlete',
        range: ProgressPreset.month.range(DateTime(2026, 11, 7)),
      );
      expect(
        report.observations.map((o) => (o.programId, o.programLabel)).toSet(),
        {
          if (system)
            (individualId, 'Individual workouts')
          else
            (null, 'Independent workouts'),
          (ordinaryId, 'Individual workouts (program)'),
        },
      );
    });
  }

  test('same-time same-slot completions keep the exact recorded set sequence',
      () async {
    final db = FakeFirebaseFirestore();
    final date = DateTime(2026, 11, 6);
    for (final id in ['b', 'a', 'c']) {
      await db.collection('workoutInstances').doc(id).set({
        'programId': 'authorization-container',
        'programVersion': 0,
        'athleteId': 'athlete',
        'workoutTemplateId': 'template',
        'workoutTemplateVersion': 1,
        'scheduledDate': '2026-11-06',
        'assignedBy': 'trainer',
        'assignedAt': Timestamp.fromDate(date),
        'status': 'completed',
        'workoutType': 'fullBody',
        'completedAt': Timestamp.fromDate(
            id == 'c' ? date.add(const Duration(days: 1)) : date),
        'createdAt': Timestamp.fromDate(date),
        'updatedAt': Timestamp.fromDate(date),
        'actualsBySlot': {
          'activity': {
            'exerciseId': 'instructions',
            'slotId': 'activity',
            'mode': 'reps',
            'setResults':
                List.generate(50, (i) => '${50 - i}:${i * 5}').join('|'),
          },
        },
      });
    }
    final repository = ActivityProgressRepository(
        instances: WorkoutInstanceRepository(firestore: db),
        templates: _Templates(db),
        programs: ProgramRepository(firestore: db));
    final report = await repository.load(
        athleteId: 'athlete',
        range: ProgressPreset.month.range(DateTime(2026, 11, 7)));
    expect(
        report.observations.map((o) => (
              o.instance.id,
              o.setIndex,
              o.setResult!.reps,
              o.setResult!.weight
            )),
        [
          for (final id in ['a', 'b', 'c'])
            for (var i = 0; i < 50; i++) (id, i, 50 - i, i * 5)
        ]);
  });

  test(
      'pages all workout categories, isolates athletes and caches pinned versions',
      () async {
    final db = FakeFirebaseFirestore();
    final templates = _Templates(db);
    final date = DateTime(2026, 11, 6);
    for (var i = 0; i < 107; i++) {
      await db.collection('workoutInstances').doc('completion-$i').set({
        'programId': 'authorization-container',
        'programVersion': 0,
        'athleteId': i == 105 ? 'other-athlete' : 'athlete',
        'workoutTemplateId': 'template',
        'workoutTemplateVersion': i == 104 ? 2 : 1,
        'scheduledDate': '2020-01-01',
        'assignedBy': 'trainer',
        'assignedAt': Timestamp.fromDate(date),
        'status': i == 106 ? 'scheduled' : 'completed',
        'workoutType': i.isEven ? 'climbingPower' : 'fullBody',
        'completedAt': Timestamp.fromDate(date),
        'createdAt': Timestamp.fromDate(date),
        'updatedAt': Timestamp.fromDate(date),
        'actualsBySlot': {
          'activity': {
            'exerciseId': 'instructions',
            'slotId': 'activity',
            'mode': 'reps',
            'reps': 8,
            'weight': 0,
          },
        },
      });
    }
    final repository = ActivityProgressRepository(
      instances: WorkoutInstanceRepository(firestore: db),
      templates: templates,
      programs: ProgramRepository(firestore: db),
    );
    final range = ProgressPreset.month.range(DateTime(2026, 11, 7));
    final report = await repository.load(athleteId: 'athlete', range: range);
    expect(report.observations, hasLength(105));
    expect(templates.calls.toSet(), {1, 2});
    expect(templates.calls, hasLength(2));
    expect(
        report.observations.every((o) => progressProgramId(o.instance) == null),
        isTrue);
    templates.missing = true;
    await expectLater(
      repository.load(athleteId: 'athlete', range: range),
      throwsStateError,
    );
  });
}
