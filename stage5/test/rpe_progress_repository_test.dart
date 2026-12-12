import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stage5/core/enums.dart';
import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/programs/data/program_repository.dart';
import 'package:stage5/features/programs/domain/program.dart';
import 'package:stage5/features/progress/data/rpe_progress_repository.dart';
import 'package:stage5/features/progress/domain/climbing_progress.dart';
import 'package:stage5/features/progress/presentation/rpe_progress_providers.dart';
import 'package:stage5/features/workouts/data/workout_instance_repository.dart';
import 'package:stage5/features/workouts/data/workout_template_repository.dart';
import 'package:stage5/features/workouts/domain/workout_instance.dart';
import 'package:stage5/features/workouts/domain/workout_template.dart';

import 'climbing_progress_repository_test.dart' show seedProgressCompletion;
import 'support/climbing_progress_fixtures.dart';

void main() {
  final range = ProgressPreset.month.range(DateTime(2026, 11, 7));
  final date = DateTime(2026, 11, 6, 12);

  RpeProgressRepository repository(
    FakeFirebaseFirestore db, {
    WorkoutInstanceRepository? instances,
  }) =>
      RpeProgressRepository(
        instances: instances ?? WorkoutInstanceRepository(firestore: db),
        templates: WorkoutTemplateRepository(firestore: db),
        programs: ProgramRepository(firestore: db),
      );

  test('all types, individual and same-name programs retain separate histories',
      () async {
    final db = FakeFirebaseFirestore();
    final programs = ProgramRepository(firestore: db);
    final individualId = await programs.ensureIndividualWorkouts('athlete');
    final ordinaryId = await programs.create(
      name: 'Individual workouts',
      type: ProgramType.personal,
      userId: 'athlete',
    );
    for (final type in WorkoutType.values) {
      await seedProgressCompletion(db, type.name, date, workoutType: type);
      await db.collection('workoutInstances').doc(type.name).update({
        'programId': type.index.isEven ? individualId : ordinaryId,
        'programVersion': type.index.isEven ? 0 : 1,
        'rpe': type.index == 0 ? null : 8,
        'actualsBySlot': {},
      });
    }
    await seedProgressCompletion(db, 'outside', range.endExclusive);
    await seedProgressCompletion(db, 'incomplete', date, status: 'pending');
    await seedProgressCompletion(db, 'other', date, athlete: 'other');
    final report =
        await repository(db).load(athleteId: 'athlete', range: range);
    expect(report.observations, hasLength(WorkoutType.values.length));
    expect(
      report.observations.map((item) => item.instanceId).toSet(),
      WorkoutType.values.map((type) => type.name).toSet(),
    );
    expect(
      report.observations.map((item) => item.programLabel).toSet(),
      {'Individual workouts', 'Individual workouts (program)'},
    );
    expect(
      report.observations.where((item) => item.recordedRpe == null),
      hasLength(1),
    );
    expect(
      report
          .bucketsFor(ProgressInterval.month)
          .expand((bucket) => bucket.recorded),
      hasLength(WorkoutType.values.length - 1),
    );
  });

  test('bounded queries, duplicates, and mismatched athlete defense', () async {
    final db = FakeFirebaseFirestore();
    final instances = _Instances(db, [
      progressInstance(id: 'a', actuals: [], date: date),
      progressInstance(id: 'b', actuals: [], date: date),
      progressInstance(id: 'a', actuals: [], date: date),
      progressInstance(id: 'outside', date: range.endExclusive),
    ]);
    final report = await repository(db, instances: instances)
        .load(athleteId: 'athlete', range: range);
    expect(instances.bounds, (range.start, range.endExclusive));
    expect(report.observations.map((item) => item.instanceId), ['a', 'b']);
    expect(
      report.observations.map((item) => item.programLabel),
      everyElement('Independent workout'),
    );
    instances.results = [progressInstance(athlete: 'other')];
    await expectLater(
      repository(db, instances: instances)
          .load(athleteId: 'athlete', range: range),
      throwsStateError,
    );
  });

  test('permission-denied program titles do not discard overall effort',
      () async {
    final db = FakeFirebaseFirestore();
    final repo = RpeProgressRepository(
      instances:
          _Instances(db, [progressInstance(date: date, programVersion: 1)]),
      templates: WorkoutTemplateRepository(firestore: db),
      programs: _DeniedPrograms(db),
    );
    final report = await repo.load(athleteId: 'athlete', range: range);
    expect(report.observations.single.recordedRpe, 7);
    expect(
      report.observations.single.programLabel,
      'Program details are not shared with you',
    );
  });

  test('unshared workout titles preserve and cache completed effort', () async {
    final db = FakeFirebaseFirestore();
    final templates = _UnavailableTemplates(db, 'permission-denied');
    final repo = RpeProgressRepository(
      instances: _Instances(db, [
        progressInstance(id: 'a', date: date),
        progressInstance(id: 'b', date: date),
      ]),
      templates: templates,
      programs: ProgramRepository(firestore: db),
    );
    final report = await repo.load(athleteId: 'athlete', range: range);
    expect(report.observations.map((item) => item.instanceId), ['a', 'b']);
    expect(report.observations.map((item) => item.recordedRpe), [7, 7]);
    expect(
      report.observations.map((item) => item.workoutName),
      everyElement('Workout title is not shared with you'),
    );
    expect(templates.reads, 1);
  });

  test('workout title connection errors still surface', () async {
    final db = FakeFirebaseFirestore();
    final repo = RpeProgressRepository(
      instances: _Instances(db, [progressInstance(date: date)]),
      templates: _UnavailableTemplates(db, 'unavailable'),
      programs: ProgramRepository(firestore: db),
    );
    await expectLater(
      repo.load(athleteId: 'athlete', range: range),
      throwsA(
        isA<FirebaseException>()
            .having((error) => error.code, 'code', 'unavailable'),
      ),
    );
  });

  test(
      'provider scopes reads to signed-in identity and invalidates on sign out',
      () async {
    final db = FakeFirebaseFirestore();
    await seedProgressCompletion(db, 'mine', date);
    await seedProgressCompletion(db, 'theirs', date, athlete: 'other');
    final auth = StreamController<User?>();
    final container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith((ref) => auth.stream),
        rpeProgressRepositoryProvider.overrideWithValue(repository(db)),
      ],
    );
    final provider = rpeProgressProvider(range);
    final subscription = container.listen(provider, (_, __) {});
    addTearDown(() async {
      subscription.close();
      container.dispose();
      await auth.close();
    });
    auth.add(_User('athlete'));
    await container.read(authStateProvider.future);
    expect(
      (await container.read(provider.future)).observations.single.instanceId,
      'mine',
    );
    auth.add(_User('other'));
    await Future<void>.delayed(Duration.zero);
    expect(
      (await container.read(provider.future)).observations.single.instanceId,
      'theirs',
    );
    auth.add(null);
    await Future<void>.delayed(Duration.zero);
    await expectLater(container.read(provider.future), throwsStateError);
  });
}

class _User extends Fake implements User {
  _User(this.uid);
  @override
  final String uid;
}

class _Instances extends WorkoutInstanceRepository {
  _Instances(FakeFirebaseFirestore db, this.results) : super(firestore: db);
  List<WorkoutInstance> results;
  (DateTime, DateTime)? bounds;

  @override
  Future<List<WorkoutInstance>> getCompletedInRange({
    required String athleteId,
    required DateTime start,
    required DateTime endExclusive,
  }) async {
    bounds = (start, endExclusive);
    return results;
  }
}

class _DeniedPrograms extends ProgramRepository {
  _DeniedPrograms(FakeFirebaseFirestore db) : super(firestore: db);
  @override
  Future<Program?> getById(String id) async => throw FirebaseException(
        plugin: 'cloud_firestore',
        code: 'permission-denied',
      );
}

class _UnavailableTemplates extends WorkoutTemplateRepository {
  _UnavailableTemplates(FakeFirebaseFirestore db, this.code)
      : super(firestore: db);
  final String code;
  int reads = 0;

  @override
  Future<WorkoutTemplate?> getById(String id) async {
    reads++;
    throw FirebaseException(plugin: 'cloud_firestore', code: code);
  }
}
