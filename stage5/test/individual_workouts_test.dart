import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:stage5/core/enums.dart';
import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/library/domain/library_metadata.dart';
import 'package:stage5/features/programs/data/enrollment_repository.dart';
import 'package:stage5/features/programs/data/program_repository.dart';
import 'package:stage5/features/programs/domain/program.dart';
import 'package:stage5/features/programs/presentation/enrollment_providers.dart';
import 'package:stage5/features/programs/presentation/program_builder_screen.dart';
import 'package:stage5/features/programs/presentation/program_providers.dart';
import 'package:stage5/features/relationships/presentation/trainer_client_relationship_providers.dart';
import 'package:stage5/features/workouts/data/workout_instance_repository.dart';
import 'package:stage5/features/workouts/data/workout_template_repository.dart';
import 'package:stage5/features/workouts/domain/workout_instance.dart';
import 'package:stage5/features/workouts/presentation/schedule_assignment_screen.dart';
import 'package:stage5/features/workouts/presentation/workout_instance_providers.dart';
import 'package:stage5/features/workouts/presentation/workout_providers.dart';

class _User extends Fake implements User {
  @override
  String get uid => 'athlete';
}

void main() {
  late FakeFirebaseFirestore db;
  late ProgramRepository programs;
  late WorkoutInstanceRepository instances;
  final individualId = Program.individualWorkoutsId('athlete');

  Future<void> seedWorkout({
    String owner = 'athlete',
    int currentVersion = 1,
    String? publishState,
    bool deleted = false,
  }) async {
    final reference = db.collection('workoutTemplates').doc('workout');
    await reference.set({
      'name': 'Owned library workout',
      'createdBy': owner,
      'currentVersion': currentVersion,
      'workoutType': 'fullBody',
      'createdAt': Timestamp.now(),
      'updatedAt': Timestamp.now(),
      'deletedAt': deleted ? Timestamp.now() : null,
    });
    await reference.collection('workoutTemplateVersions').doc('1').set({
      'versionNumber': 1,
      'publishedAt': Timestamp.now(),
      if (publishState != null) 'publishState': publishState,
    });
  }

  Future<String> assign({String athlete = 'athlete', int version = 1}) =>
      instances.assignWorkout(
        programId: individualId,
        athleteId: athlete,
        assignedBy: 'athlete',
        workoutTemplateId: 'workout',
        workoutTemplateVersion: version,
        workoutType: WorkoutType.fullBody,
        scheduledDate: '2099-01-01',
      );

  setUp(() async {
    db = FakeFirebaseFirestore();
    programs = ProgramRepository(firestore: db);
    instances = WorkoutInstanceRepository(firestore: db);
    await seedWorkout();
  });

  test('lazy concurrent scheduling shares one immutable container', () async {
    expect((await db.collection('programs').get()).docs, isEmpty);
    final ids = await Future.wait([assign(), assign()]);
    expect(ids.toSet(), hasLength(2));
    final containers = await db.collection('programs').get();
    expect(containers.docs, hasLength(1));
    expect(containers.docs.single.id, individualId);
    expect(
      (await programs.getById(individualId))!.isIndividualWorkouts,
      isTrue,
    );
    expect(await programs.watchAll('athlete').first, isEmpty);
    for (final id in ids) {
      final data =
          (await db.collection('workoutInstances').doc(id).get()).data()!;
      expect(data['programId'], individualId);
      expect(data['programOwnerId'], 'athlete');
      expect(data['programVersion'], 0);
      expect(data['workoutTemplateVersion'], 1);
      expect(data['athleteProgramInstanceId'], isNull);
    }
  });

  test('legacy names and history are untouched, no marker is ordinary',
      () async {
    for (final name in ['Self', 'Individual workouts']) {
      final id = await programs.create(
        name: name,
        type: ProgramType.personal,
        userId: 'athlete',
      );
      final original = (await db.collection('programs').doc(id).get()).data();
      await assign();
      expect((await programs.getById(id))!.isSystem, isFalse);
      expect(
        (await programs.getById(id))!.schedulingLabel,
        name == 'Self' ? 'Self' : 'Individual workouts (program)',
      );
      expect((await db.collection('programs').doc(id).get()).data(), original);
    }
    expect(await programs.watchAll('athlete').first, hasLength(2));
  });

  test('system filtering preserves the ordinary program library limit',
      () async {
    for (var i = 0; i < maxLibraryItemsPerView; i++) {
      await db.collection('programs').doc('ordinary-$i').set({
        'name': 'Program $i',
        'ownerId': 'athlete',
        'deletedAt': null,
        'updatedAt': Timestamp.fromDate(DateTime(2026, 1, 1)),
      });
    }
    await assign();
    expect(
      await programs.watchAll('athlete').first,
      hasLength(maxLibraryItemsPerView),
    );
  });

  test('reserved document collision is never overwritten', () async {
    await db.collection('programs').doc(individualId).set({
      'name': 'Self',
      'ownerId': 'athlete',
      'type': 'personal',
    });
    final before =
        (await db.collection('programs').doc(individualId).get()).data();
    await expectLater(assign(), throwsStateError);
    expect(
      (await db.collection('programs').doc(individualId).get()).data(),
      before,
    );
    expect((await db.collection('workoutInstances').get()).docs, isEmpty);
  });

  test('only self-owned published live versions can create a container',
      () async {
    await expectLater(assign(athlete: 'other'), throwsStateError);
    await seedWorkout(owner: 'other');
    await expectLater(assign(), throwsStateError);
    await seedWorkout(currentVersion: 0);
    await expectLater(assign(), throwsStateError);
    await seedWorkout(deleted: true);
    await expectLater(assign(), throwsStateError);
    await seedWorkout(publishState: 'draft');
    await expectLater(assign(), throwsStateError);
    await seedWorkout(publishState: 'deleting');
    await expectLater(assign(), throwsStateError);
    await seedWorkout();
    await expectLater(assign(version: 2), throwsStateError);
    expect((await db.collection('programs').get()).docs, isEmpty);
    expect((await db.collection('workoutInstances').get()).docs, isEmpty);
  });

  test('recurrence uses same container and pinned workout version', () async {
    final count = await instances.assignRecurringWorkouts(
      programId: individualId,
      athleteId: 'athlete',
      assignedBy: 'athlete',
      workoutTemplateId: 'workout',
      workoutTemplateVersion: 1,
      workoutType: WorkoutType.fullBody,
      startDate: '2099-01-01',
      recurrence: Recurrence(
        pattern: RecurrencePattern.custom,
        intervalDays: 2,
        endDate: '2099-01-05',
      ),
    );
    expect(count, 3);
    final docs = (await db.collection('workoutInstances').get()).docs;
    expect(
      docs.map((d) => d.data()['scheduledDate']).toSet(),
      {'2099-01-01', '2099-01-03', '2099-01-05'},
    );
    expect(docs.every((d) => d.data()['programId'] == individualId), isTrue);
    expect(
      docs.where((d) => d.data()['isRecurrenceRoot'] == true),
      hasLength(1),
    );
  });

  test('system containers reject all template mutations and enrollment',
      () async {
    await assign();
    final operations = <Future<void> Function()>[
      () =>
          programs.update(id: individualId, name: 'Changed', userId: 'athlete'),
      () => programs.updateType(
            id: individualId,
            type: ProgramType.assignable,
            userId: 'athlete',
          ),
      () => programs.setFolder(
            id: individualId,
            folderId: null,
            userId: 'athlete',
          ),
      () => programs.updateOrganization(
            id: individualId,
            tags: [],
            folderId: null,
            userId: 'athlete',
          ),
      () => programs.softDelete(individualId, 'athlete'),
      () async {
        await programs.publishVersion(
          programId: individualId,
          entries: [],
          userId: 'athlete',
        );
      },
      () async {
        await programs.copyProgram(
          sourceProgramId: individualId,
          userId: 'athlete',
        );
      },
      () async {
        await instances.assignProgram(
          programId: individualId,
          athleteId: 'athlete',
          assignedBy: 'athlete',
          startDate: '2099-01-01',
        );
      },
    ];
    for (final operation in operations) {
      await expectLater(operation(), throwsStateError);
    }
    await expectLater(
      programs.ensureIndividualWorkouts('other').then(
            (_) => instances.assignWorkout(
              programId: individualId,
              athleteId: 'other',
              assignedBy: 'other',
              workoutTemplateId: 'workout',
              workoutTemplateVersion: 1,
              workoutType: WorkoutType.fullBody,
              scheduledDate: '2099-01-01',
            ),
          ),
      throwsStateError,
    );
    await expectLater(
      EnrollmentRepository(firestore: db).enrollAthlete(
        programId: individualId,
        athleteId: 'athlete',
        addedBy: 'athlete',
      ),
      throwsStateError,
    );
  });

  testWidgets(
      'direct system program URL exposes no editing or whole assignment',
      (tester) async {
    await assign();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authStateProvider.overrideWith((ref) => Stream.value(_User())),
          programRepositoryProvider.overrideWithValue(programs),
        ],
        child: MaterialApp(home: ProgramBuilderScreen(programId: individualId)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Individual workouts'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.byTooltip('Delete program'), findsNothing);
    expect(find.text('Assign Program'), findsNothing);
  });

  for (final recurring in [false, true]) {
    testWidgets(
        'library entry opens without writing, cancel then schedule yourself: recurring=$recurring',
        (tester) async {
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, __) => const Scaffold(body: Text('Library')),
          ),
          GoRoute(
            path: '/assign',
            builder: (_, __) => ScheduleAssignmentScreen(
              selfService: true,
              preselectedWorkoutId: 'workout',
              preselectedDate: DateTime(2099, 1, 1),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authStateProvider.overrideWith((ref) => Stream.value(_User())),
            programRepositoryProvider.overrideWithValue(programs),
            workoutInstanceRepositoryProvider.overrideWithValue(instances),
            workoutTemplateRepositoryProvider
                .overrideWithValue(WorkoutTemplateRepository(firestore: db)),
            programsProvider.overrideWith((ref) => Stream.value([])),
            programFoldersProvider.overrideWith((ref) => Stream.value([])),
            ownerEnrollmentsProvider.overrideWith((ref) => Stream.value([])),
            trainerClientsProvider.overrideWith((ref) => Stream.value([])),
            myEnrolledProgramsProvider.overrideWith((ref) async => []),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();
      router.push('/assign');
      await tester.pumpAndSettle();
      expect(find.text('Individual workouts'), findsOneWidget);
      expect(find.text('Owned library workout (v1)'), findsOneWidget);
      expect((await db.collection('programs').get()).docs, isEmpty);
      router.pop();
      await tester.pumpAndSettle();
      expect((await db.collection('programs').get()).docs, isEmpty);
      router.push('/assign');
      await tester.pumpAndSettle();
      if (recurring) {
        await tester.scrollUntilVisible(find.text('Recurring'), 250);
        await tester.tap(find.text('Recurring'));
        await tester.pumpAndSettle();
        expect(find.text('Pattern'), findsOneWidget);
      }
      final submit =
          find.text(recurring ? 'Schedule 5 Workouts' : 'Assign Workout');
      await tester.scrollUntilVisible(submit, 250);
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(
        (await db.collection('workoutInstances').get()).docs,
        hasLength(recurring ? 5 : 1),
      );
      expect((await db.collection('programs').get()).docs, hasLength(1));
      expect(find.text('Library'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
