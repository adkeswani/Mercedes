import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:stage5/features/workouts/data/workout_completion_draft_repository.dart';
import 'package:stage5/features/workouts/data/workout_draft_local_store_contract.dart';
import 'package:stage5/features/workouts/data/workout_draft_local_store_map.dart';
import 'package:stage5/features/workouts/domain/workout_completion_draft.dart';

void main() {
  late FakeFirebaseFirestore firestore;
  late _FakeLocalStore localStore;
  late WorkoutCompletionDraftRepository repository;

  setUp(() async {
    firestore = FakeFirebaseFirestore();
    localStore = _FakeLocalStore();
    repository = WorkoutCompletionDraftRepository(
      firestore: firestore,
      localStore: localStore,
    );
    await firestore.collection('workoutInstances').doc('instance-1').set({
      'athleteId': 'athlete-1',
      'status': 'scheduled',
    });
  });

  WorkoutCompletionDraft draft({
    int revision = 1,
    String athleteId = 'athlete-1',
    String instanceId = 'instance-1',
    String clientId = 'client-a',
    int rpe = 6,
  }) {
    return WorkoutCompletionDraft(
      instanceId: instanceId,
      athleteId: athleteId,
      rpe: rpe,
      durationMinutes: 45,
      revision: revision,
      clientId: clientId,
      updatedAt: DateTime.utc(2026, 10, 4, 12, revision),
      sourceRoute: '/athlete/workouts/$instanceId',
    );
  }

  Future<WorkoutCompletionDraft> climbingDraft({
    int revision = 1,
    String clientId = 'client-a',
  }) async {
    final ids = [for (var i = 0; i < 9; i++) 'row-$i'];
    final slotIds = [for (var i = 0; i < 9; i++) 'slot-$i'];
    await firestore.collection('workoutInstances').doc('instance-1').update({
      'workoutTemplateId': 'workout',
      'workoutTemplateVersion': 1,
    });
    await firestore
        .collection('workoutTemplates')
        .doc('workout')
        .collection('workoutTemplateVersions')
        .doc('1')
        .set({
      'storageFormat': 'typedWorkoutBlocksV1',
      'publishState': 'published',
      'slotIds': slotIds,
      'slots': [
        for (var i = 0; i < 9; i++) {'slotId': slotIds[i], 'blockSortOrder': i},
      ],
      'blocks': [
        for (var i = 0; i < 9; i++) {'type': 'climbingCircuit', 'rowIds': ids},
      ],
    });
    return draft(revision: revision, clientId: clientId).copyWith(slotInputs: {
      for (final slotId in slotIds)
        slotId: {
          'climbingType': 'climbingCircuit',
          'notes': 'Circuit note',
          'rpe': null,
          'circuitRows': [
            for (final id in ids)
              {
                'rowId': id,
                'completed': true,
                'notes': 'Controlled',
                'rpe': 7,
              },
          ],
        },
    });
  }

  test('discard clears both drafts but leaves the workout scheduled', () async {
    await repository.save(draft());
    await repository.discard(
        instanceId: 'instance-1',
        athleteId: 'athlete-1',
        expectedRevision: 1,
        expectedEpoch: 0);
    expect(localStore.value, isNull);
    final instance = firestore.collection('workoutInstances').doc('instance-1');
    expect((await instance.get()).data()!['status'], 'scheduled');
    expect(
        (await instance.collection('completionDrafts').doc('current').get())
            .exists,
        isFalse);
    expect(
        (await repository.load(
                instanceId: 'instance-1',
                athleteId: 'athlete-1',
                currentClientId: 'client-a'))
            .draft,
        isNull);
  });

  test('discard rejects another owner and terminal workouts', () async {
    await repository.save(draft());
    await expectLater(
        repository.discard(
            instanceId: 'instance-1',
            athleteId: 'other',
            expectedRevision: 1,
            expectedEpoch: 0),
        throwsStateError);
    expect(localStore.value, isNotNull);
    await firestore
        .collection('workoutInstances')
        .doc('instance-1')
        .update({'status': 'completed'});
    await expectLater(
        repository.discard(
            instanceId: 'instance-1',
            athleteId: 'athlete-1',
            expectedRevision: 1,
            expectedEpoch: 0),
        throwsStateError);
    expect(localStore.value, isNotNull);
  });

  test('discard preserves newer progress from another editor', () async {
    await repository.save(draft(revision: 3, clientId: 'other'));
    localStore.value = draft(revision: 1);
    await expectLater(
        repository.discard(
            instanceId: 'instance-1',
            athleteId: 'athlete-1',
            expectedRevision: 1,
            expectedEpoch: 0),
        throwsStateError);
    expect(localStore.value!.revision, 1);
    expect(
        (await firestore
                .collection('workoutInstances')
                .doc('instance-1')
                .collection('completionDrafts')
                .doc('current')
                .get())
            .data()!['revision'],
        3);
  });

  test('discard fences stale autosaves and allows a newly opened editor',
      () async {
    await repository.save(draft());
    await repository.discard(
        instanceId: 'instance-1',
        athleteId: 'athlete-1',
        expectedRevision: 1,
        expectedEpoch: 0);
    await expectLater(repository.save(draft(revision: 99, clientId: 'stale')),
        throwsStateError);
    final restored = await repository.load(
        instanceId: 'instance-1',
        athleteId: 'athlete-1',
        currentClientId: 'fresh');
    expect(restored.draft, isNull);
    expect(restored.draftEpoch, 1);
    expect(localStore.value, isNull);
    await repository.save(draft(clientId: 'fresh').copyWith(draftEpoch: 1));
    expect(
        (await repository.load(
                instanceId: 'instance-1',
                athleteId: 'athlete-1',
                currentClientId: 'fresh'))
            .draft!
            .draftEpoch,
        1);
  });

  test('stale autosaves cannot overwrite or clear fresh device-only progress',
      () async {
    final storage = <String, String>{};
    final device = MapWorkoutDraftLocalStore(storage);
    final shared = WorkoutCompletionDraftRepository(
        firestore: firestore, localStore: device);
    await shared.save(draft());
    await shared.discard(
        instanceId: 'instance-1',
        athleteId: 'athlete-1',
        expectedRevision: 1,
        expectedEpoch: 0);
    final fresh = draft(clientId: 'fresh', rpe: 9)
        .copyWith(draftEpoch: 1, athleteNotes: 'Unsynced fresh results');
    await device.write(fresh);
    await expectLater(
        shared.save(draft(revision: 99, clientId: 'old')), throwsStateError);
    expect((await device.read('instance-1'))!.athleteNotes, fresh.athleteNotes);
    await device.delete('instance-1', throughEpoch: 0);
    expect((await device.read('instance-1'))!.draftEpoch, 1);
    final recovered = await shared.load(
        instanceId: 'instance-1',
        athleteId: 'athlete-1',
        currentClientId: 'fresh');
    expect(recovered.draft!.athleteNotes, fresh.athleteNotes);
  });

  test('discarded climbing inputs restart in a fresh snapshot', () async {
    final old = await climbingDraft(revision: 8);
    await repository.save(old);
    final header = firestore
        .collection('workoutInstances')
        .doc('instance-1')
        .collection('completionDrafts')
        .doc('current');
    expect((await header.collection('climbingInputs').get()).docs, isNotEmpty);
    await repository.discard(
        instanceId: 'instance-1',
        athleteId: 'athlete-1',
        expectedRevision: 8,
        expectedEpoch: 0);
    final fresh = old.copyWith(revision: 1, draftEpoch: 1);
    await repository.save(fresh);
    expect((await header.get()).data()!['inputSnapshotId'], isNotNull);
    final restored = await repository.load(
        instanceId: 'instance-1',
        athleteId: 'athlete-1',
        currentClientId: 'client-a');
    expect(restored.draft!.revision, 1);
    expect(restored.draft!.slotInputs,
        WorkoutCompletionDraft.fromMap(fresh.toMap()).slotInputs);
  });

  test('discarded free-climb rows cannot contaminate restarted progress',
      () async {
    final base = await climbingDraft(revision: 8);
    final version = firestore
        .collection('workoutTemplates')
        .doc('workout')
        .collection('workoutTemplateVersions')
        .doc('1');
    final blocks = (await version.get()).data()!['blocks'] as List;
    blocks[0] = <String, dynamic>{'type': 'freeClimbing'};
    await version.update({'blocks': blocks});
    final input = <String, dynamic>{
      'climbingType': 'freeClimbing',
      'notes': '',
      'rpe': null,
      'freeRows': [
        for (var i = 0; i < 2; i++)
          {
            'rowId': 'climb-$i',
            'gradingSystem': 'vScale',
            'grade': 'V2',
            'attempts': '1',
            'sent': false,
            'notes': ''
          }
      ],
    };
    await repository.save(base.copyWith(slotInputs: {'slot-0': input}));
    await repository.discard(
        instanceId: 'instance-1',
        athleteId: 'athlete-1',
        expectedRevision: 8,
        expectedEpoch: 0);
    final freshInput = {...input, 'freeRows': <Map<String, dynamic>>[]};
    await repository.save(base.copyWith(
        revision: 1, draftEpoch: 1, slotInputs: {'slot-0': freshInput}));
    localStore.value = null;
    final restored = await repository.load(
        instanceId: 'instance-1',
        athleteId: 'athlete-1',
        currentClientId: 'client-a');
    expect(restored.draft!.slotInputs['slot-0']!['freeRows'], isEmpty);
  });

  test('rejects stale editor saves and preserves the device draft', () async {
    final pinned = draft().copyWith(
      workoutTemplateId: 'workout',
      workoutTemplateVersion: 1,
    );
    final instance = firestore.collection('workoutInstances').doc('instance-1');
    await instance.update({
      'workoutTemplateId': 'workout',
      'workoutTemplateVersion': 2,
    });
    await expectLater(repository.save(pinned), throwsStateError);
    expect(localStore.value?.workoutTemplateVersion, 1);
    expect(
        (await instance.collection('completionDrafts').doc('current').get())
            .exists,
        isFalse);
    await expectLater(
      repository.load(
        instanceId: 'instance-1',
        athleteId: 'athlete-1',
        currentClientId: 'client-a',
      ),
      throwsStateError,
    );
    expect(localStore.value?.workoutTemplateVersion, 1);
  });

  test('saves and restores progress against the same pinned workout', () async {
    await firestore.collection('workoutInstances').doc('instance-1').update({
      'workoutTemplateId': 'workout',
      'workoutTemplateVersion': 2,
    });
    await repository.save(draft().copyWith(
      workoutTemplateId: 'workout',
      workoutTemplateVersion: 2,
    ));
    localStore.value = null;
    final restored = await repository.load(
      instanceId: 'instance-1',
      athleteId: 'athlete-1',
      currentClientId: 'client-a',
    );
    expect(restored.draft?.workoutTemplateVersion, 2);
  });

  test('saved draft indicator follows server creation and removal', () async {
    final values = StreamIterator(repository.watchHasSavedDraft(
      instanceId: 'instance-1',
      athleteId: 'athlete-1',
    ));
    addTearDown(values.cancel);
    await values.moveNext();
    expect(values.current, isFalse);
    final header = firestore
        .collection('workoutInstances')
        .doc('instance-1')
        .collection('completionDrafts')
        .doc('current');
    await header.set(draft().toMap());
    await values.moveNext();
    expect(values.current, isTrue);
    await header.delete();
    await values.moveNext();
    expect(values.current, isFalse);
    expect(localStore.value, isNull);
  });

  test('saved draft indicator recognizes device-only progress without writing',
      () async {
    localStore.value = draft();
    expect(
      await repository
          .watchHasSavedDraft(
            instanceId: 'instance-1',
            athleteId: 'athlete-1',
          )
          .first,
      isTrue,
    );
    final header = await firestore
        .collection('workoutInstances')
        .doc('instance-1')
        .collection('completionDrafts')
        .doc('current')
        .get();
    expect(header.exists, isFalse);
  });

  test('saved draft indicator reads climbing metadata without child hydration',
      () async {
    await firestore
        .collection('workoutInstances')
        .doc('instance-1')
        .collection('completionDrafts')
        .doc('current')
        .set({
      ...draft().toMap(),
      'climbingSlotIds': ['climbing-slot'],
    });
    expect(
      await repository
          .watchHasSavedDraft(
            instanceId: 'instance-1',
            athleteId: 'athlete-1',
          )
          .first,
      isTrue,
    );
    expect(localStore.value, isNull);
  });

  test('saved draft indicator rejects another athlete device draft', () async {
    localStore.value = draft(athleteId: 'athlete-2');
    await expectLater(
      repository.watchHasSavedDraft(
        instanceId: 'instance-1',
        athleteId: 'athlete-1',
      ),
      emitsError(isA<StateError>()),
    );
  });

  test('saved draft indicator surfaces invalid server metadata', () async {
    await firestore
        .collection('workoutInstances')
        .doc('instance-1')
        .collection('completionDrafts')
        .doc('current')
        .set({'schemaVersion': 99});
    await expectLater(
      repository.watchHasSavedDraft(
        instanceId: 'instance-1',
        athleteId: 'athlete-1',
      ),
      emitsError(isA<FormatException>()),
    );
  });

  test('saved draft indicator rejects mismatched server ownership', () async {
    await firestore
        .collection('workoutInstances')
        .doc('instance-1')
        .collection('completionDrafts')
        .doc('current')
        .set(draft(athleteId: 'athlete-2').toMap());
    await expectLater(
      repository.watchHasSavedDraft(
        instanceId: 'instance-1',
        athleteId: 'athlete-1',
      ),
      emitsError(isA<StateError>()),
    );
  });

  test(
      'diagnostics retain exact attempted and authoritative conflict revisions',
      () async {
    await repository.save(draft(revision: 8, clientId: 'other-tab'));
    final events = <Map<String, Object?>>[];
    repository = WorkoutCompletionDraftRepository(
      firestore: firestore,
      localStore: localStore,
      onDiagnostic: events.add,
    );
    final result = await repository.save(draft(revision: 4));
    expect(result.status, WorkoutDraftSaveStatus.conflict);
    final decision =
        events.singleWhere((event) => event['phase'] == 'transaction-decision');
    final returned =
        events.singleWhere((event) => event['phase'] == 'save-result');
    for (final event in [decision, returned]) {
      expect(event['clientId'], 'client-a');
      expect(event['revision'], 4);
      expect(event['serverClientId'], 'other-tab');
      expect(event['serverRevision'], 8);
      expect(event['status'], 'conflict');
    }
    expect(decision['transactionAttempt'], 1);
    expect(events.map((event) => event['phase']), [
      'save-start',
      'save-local-written',
      'transaction-start',
      'transaction-decision',
      'save-result',
      'save-authoritative-local-written',
      'save-return',
    ]);
    expect(events.every((event) => event['operation'] == 1), isTrue);
    expect(events.join(), isNot(contains('athlete-1')));
  });

  test(
      'diagnostics distinguish historical-client restore sync from current tab',
      () async {
    localStore.value = draft(revision: 8, clientId: 'historical-tab');
    await repository.save(draft(revision: 4));
    localStore.value = draft(revision: 8, clientId: 'historical-tab');
    final events = <Map<String, Object?>>[];
    repository = WorkoutCompletionDraftRepository(
      firestore: firestore,
      localStore: localStore,
      onDiagnostic: events.add,
    );
    await repository.load(
      instanceId: 'instance-1',
      athleteId: 'athlete-1',
      currentClientId: 'client-a',
    );
    final sync =
        events.singleWhere((event) => event['phase'] == 'load-sync-local');
    expect(sync['operation'], 1);
    expect(sync['currentClientId'], 'client-a');
    expect(sync['clientId'], 'historical-tab');
    expect(sync['revision'], 8);
    final save = events.singleWhere((event) => event['phase'] == 'save-start');
    expect(save['operation'], 2);
    expect(save['clientId'], 'historical-tab');
    expect(events.indexOf(sync), lessThan(events.indexOf(save)));
    expect(localStore.value!.clientId, 'historical-tab');
  });

  test('rejects climbing recovery against an unpublished pinned version',
      () async {
    final value = await climbingDraft(revision: 2);
    await firestore
        .collection('workoutTemplates')
        .doc('workout')
        .collection('workoutTemplateVersions')
        .doc('1')
        .update({'publishState': 'draft'});
    await expectLater(repository.save(value), throwsFormatException);
    expect(
        (await firestore
                .collection('workoutInstances')
                .doc('instance-1')
                .collection('completionDrafts')
                .doc('current')
                .get())
            .exists,
        isFalse);
  });

  test('atomically stores and restores nine slots with nine climbing rows each',
      () async {
    final value = await climbingDraft(revision: 2);
    expect((await repository.save(value)).status, WorkoutDraftSaveStatus.saved);
    final ref = firestore
        .collection('workoutInstances')
        .doc('instance-1')
        .collection('completionDrafts')
        .doc('current');
    final primary = (await ref.get()).data()!;
    expect(primary['climbingSlotIds'], value.slotInputs.keys.toList());
    expect(primary['slotInputs'], isEmpty);
    expect((await ref.collection('climbingInputs').get()).docs.length, 9);
    localStore.value = null;
    final restored = await repository.load(
      instanceId: 'instance-1',
      athleteId: 'athlete-1',
      currentClientId: 'client-a',
    );
    expect(restored.kind, WorkoutDraftRestoreKind.server);
    expect(restored.draft!.slotInputs.length, 9);
    expect(restored.draft!.slotInputs['slot-8']!['circuitRows'],
        value.slotInputs['slot-8']!['circuitRows']);
  });

  for (final count in [20, 50, 100]) {
    test('restores $count free climbs and only writes modified rows', () async {
      final base = await climbingDraft(revision: 1);
      final version = firestore
          .collection('workoutTemplates')
          .doc('workout')
          .collection('workoutTemplateVersions')
          .doc('1');
      final pinned = (await version.get()).data()!;
      final blocks = (pinned['blocks'] as List).cast<Map<String, dynamic>>();
      blocks[0] = {'type': 'freeClimbing'};
      await version.update({'blocks': blocks});
      final input = {
        'climbingType': 'freeClimbing',
        'notes': 'Session',
        'rpe': 7,
        'freeRows': <Map<String, dynamic>>[
          for (var i = 0; i < count; i++)
            {
              'rowId': 'climb-$i',
              'gradingSystem': 'vScale',
              'grade': 'V2',
              'attempts': '1',
              'sent': false,
              'notes': 'Row $i'
            },
        ],
      };
      final first = base.copyWith(slotInputs: {'slot-0': input});
      await repository.save(first);
      final ref = firestore
          .collection('workoutInstances')
          .doc('instance-1')
          .collection('completionDrafts')
          .doc('current')
          .collection('climbingInputs')
          .doc('slot-0');
      expect((await ref.get()).data()!['freeRows'], isNull);
      expect((await ref.collection('climbs').get()).docs, hasLength(count));
      localStore.value = null;
      final restored = await repository.load(
          instanceId: 'instance-1',
          athleteId: 'athlete-1',
          currentClientId: 'client-a');
      expect(
          restored.draft!.slotInputs['slot-0']!['freeRows'], input['freeRows']);
      final rows = (input['freeRows'] as List).cast<Map<String, dynamic>>();
      rows[0] = {...rows[0], 'attempts': '3'};
      await repository
          .save(first.copyWith(revision: 2, slotInputs: {'slot-0': input}));
      final stored = await ref.collection('climbs').get();
      expect(stored.docs.where((doc) => doc.data()['revision'] == 2),
          hasLength(1));
      expect(
          (await ref.collection('climbs').doc('climb-0').get())
              .data()!['attempts'],
          '3');
      rows.removeAt(1);
      await repository
          .save(first.copyWith(revision: 3, slotInputs: {'slot-0': input}));
      expect((await ref.collection('climbs').doc('climb-1').get()).exists,
          isFalse);
      localStore.value = null;
      final afterDelete = await repository.load(
          instanceId: 'instance-1',
          athleteId: 'athlete-1',
          currentClientId: 'client-a');
      expect(afterDelete.draft!.slotInputs['slot-0']!['freeRows'], rows);
    });
  }

  test('sharded conflict retains authoritative climbing inputs', () async {
    final current = await climbingDraft(revision: 4, clientId: 'other-tab');
    await repository.save(current);
    final stale = current.copyWith(rpe: 2);
    final incoming = WorkoutCompletionDraft(
      instanceId: stale.instanceId,
      athleteId: stale.athleteId,
      rpe: stale.rpe,
      durationMinutes: stale.durationMinutes,
      revision: 4,
      clientId: 'current-tab',
      updatedAt: stale.updatedAt,
      sourceRoute: stale.sourceRoute,
      slotInputs: stale.slotInputs,
    );
    final result = await repository.save(incoming);
    expect(result.status, WorkoutDraftSaveStatus.conflict);
    expect(result.authoritativeDraft!.clientId, 'other-tab');
    expect(result.authoritativeDraft!.rpe, current.rpe);
    expect(result.authoritativeDraft!.slotInputs['slot-8']!['circuitRows'],
        current.slotInputs['slot-8']!['circuitRows']);
  });

  test('rejects missing or mismatched climbing draft generations', () async {
    await repository.save(await climbingDraft(revision: 2));
    final child = firestore
        .collection('workoutInstances')
        .doc('instance-1')
        .collection('completionDrafts')
        .doc('current')
        .collection('climbingInputs')
        .doc('slot-8');
    localStore.value = null;
    repository = WorkoutCompletionDraftRepository(
      firestore: firestore,
      localStore: localStore,
    );
    await child.update({'revision': 1});
    await expectLater(
      repository.load(
        instanceId: 'instance-1',
        athleteId: 'athlete-1',
        currentClientId: 'client-a',
      ),
      throwsFormatException,
    );
    await child.delete();
    await expectLater(
      repository.load(
        instanceId: 'instance-1',
        athleteId: 'athlete-1',
        currentClientId: 'client-a',
      ),
      throwsFormatException,
    );
  });

  test('saves locally and on the server', () async {
    final result = await repository.save(draft());

    expect(result.status, WorkoutDraftSaveStatus.saved);
    expect(localStore.value?.revision, 1);
    final server = await firestore
        .collection('workoutInstances')
        .doc('instance-1')
        .collection('completionDrafts')
        .doc('current')
        .get();
    expect(server.data()?['revision'], 1);
  });

  test('restores server-newer and local-newer conflicts deterministically',
      () async {
    await repository.save(draft(revision: 2));
    localStore.value = draft(revision: 1, clientId: 'client-local');
    var restored = await repository.load(
      instanceId: 'instance-1',
      athleteId: 'athlete-1',
      currentClientId: 'client-a',
    );
    expect(restored.kind, WorkoutDraftRestoreKind.conflict);
    expect(restored.draft?.revision, 2);

    localStore.value = draft(revision: 3, clientId: 'client-local');
    restored = await repository.load(
      instanceId: 'instance-1',
      athleteId: 'athlete-1',
      currentClientId: 'client-a',
    );
    expect(restored.kind, WorkoutDraftRestoreKind.local);
    expect(restored.draft?.revision, 3);
    final synchronized = await firestore
        .collection('workoutInstances')
        .doc('instance-1')
        .collection('completionDrafts')
        .doc('current')
        .get();
    expect(synchronized.data()?['revision'], 3);
  });

  test('caches a server-only draft locally for later offline restore',
      () async {
    await repository.save(draft(revision: 2));
    localStore.value = null;

    final restored = await repository.load(
      instanceId: 'instance-1',
      athleteId: 'athlete-1',
      currentClientId: 'client-a',
    );

    expect(restored.kind, WorkoutDraftRestoreKind.server);
    expect(localStore.value?.revision, 2);
  });

  test('rejects a stale write from a second tab', () async {
    await repository.save(draft(revision: 4, clientId: 'new-tab', rpe: 8));

    final result = await repository.save(
      draft(revision: 4, clientId: 'old-tab', rpe: 3),
    );

    expect(result.status, WorkoutDraftSaveStatus.conflict);
    expect(result.authoritativeDraft?.clientId, 'new-tab');
    expect(result.authoritativeDraft?.rpe, 8);

    final staleAsyncResult = await repository.save(
      draft(revision: 3, clientId: 'old-tab', rpe: 2),
    );
    expect(staleAsyncResult.status, WorkoutDraftSaveStatus.conflict);
    expect(staleAsyncResult.authoritativeDraft?.rpe, 8);
  });

  test('same-tab recreation restores without a false conflict', () async {
    const stableClientId = 'stable-tab-client';
    await repository.save(
      draft(revision: 4, clientId: stableClientId, rpe: 8),
    );
    final recreatedRepository = WorkoutCompletionDraftRepository(
      firestore: firestore,
      localStore: localStore,
    );

    final restored = await recreatedRepository.load(
      instanceId: 'instance-1',
      athleteId: 'athlete-1',
      currentClientId: stableClientId,
    );

    expect(restored.kind, WorkoutDraftRestoreKind.server);
    expect(restored.draft?.clientId, stableClientId);
    expect(restored.message, isNot(contains('another')));
  });

  test('same-client lifecycle save racing recreation is idempotent', () async {
    const stableClientId = 'stable-tab-client';
    await repository.save(
      draft(revision: 4, clientId: stableClientId, rpe: 8),
    );
    final recreatedRepository = WorkoutCompletionDraftRepository(
      firestore: firestore,
      localStore: localStore,
    );

    final duplicate = await recreatedRepository.save(
      draft(revision: 4, clientId: stableClientId, rpe: 3),
    );

    expect(duplicate.status, WorkoutDraftSaveStatus.saved);
    expect(localStore.value?.clientId, stableClientId);
    expect(localStore.value?.rpe, 8);
  });

  test('adopts a newer same-client server revision without conflict', () async {
    await repository.save(draft(revision: 3, clientId: 'client-a', rpe: 8));
    localStore.value = draft(revision: 2, clientId: 'client-a', rpe: 6);

    final restored = await repository.load(
      instanceId: 'instance-1',
      athleteId: 'athlete-1',
      currentClientId: 'client-a',
    );

    expect(restored.kind, WorkoutDraftRestoreKind.server);
    expect(restored.draft?.revision, 3);
    expect(restored.draft?.rpe, 8);
    expect(restored.message, isNot(contains('another')));
    expect(localStore.value?.revision, 3);
  });

  test('reports a newer different-client server revision as conflict',
      () async {
    await repository.save(draft(revision: 3, clientId: 'other-tab', rpe: 8));
    localStore.value = draft(revision: 2, clientId: 'current-tab', rpe: 6);

    final restored = await repository.load(
      instanceId: 'instance-1',
      athleteId: 'athlete-1',
      currentClientId: 'current-tab',
    );

    expect(restored.kind, WorkoutDraftRestoreKind.conflict);
    expect(restored.draft?.clientId, 'other-tab');
    expect(restored.draft?.revision, 3);
  });

  test('syncs a newer same-client local revision as pending progress',
      () async {
    await repository.save(draft(revision: 2, clientId: 'client-a', rpe: 6));
    localStore.value = draft(revision: 3, clientId: 'client-a', rpe: 8);

    final restored = await repository.load(
      instanceId: 'instance-1',
      athleteId: 'athlete-1',
      currentClientId: 'client-a',
    );

    expect(restored.kind, WorkoutDraftRestoreKind.local);
    expect(restored.draft?.revision, 3);
    expect(restored.draft?.rpe, 8);
    final server = await firestore
        .collection('workoutInstances')
        .doc('instance-1')
        .collection('completionDrafts')
        .doc('current')
        .get();
    expect(server.data()?['revision'], 3);
  });

  test('stale same-client save adopts a late lifecycle revision', () async {
    await repository.save(draft(revision: 4, clientId: 'client-a', rpe: 8));

    final result = await repository.save(
      draft(revision: 3, clientId: 'client-a', rpe: 6),
    );

    expect(result.status, WorkoutDraftSaveStatus.saved);
    expect(result.authoritativeDraft?.revision, 4);
    expect(result.authoritativeDraft?.rpe, 8);
    expect(localStore.value?.revision, 4);
  });

  test('transaction retries do not retain a superseded conflict decision', () {
    final pending = draft(revision: 4, clientId: 'current-tab', rpe: 8);
    final supersededAttempt = decideWorkoutDraftSaveAttempt(
      draft: pending,
      server: draft(revision: 4, clientId: 'other-tab', rpe: 6),
    );
    final finalAttempt = decideWorkoutDraftSaveAttempt(
      draft: pending,
      server: draft(revision: 4, clientId: 'current-tab', rpe: 8),
    );

    expect(
      supersededAttempt.result.status,
      WorkoutDraftSaveStatus.conflict,
    );
    expect(finalAttempt.result.status, WorkoutDraftSaveStatus.saved);
    expect(finalAttempt.result.authoritativeDraft?.clientId, 'current-tab');
  });

  test('rejects ownership mismatch and completed instances', () async {
    expect(
      () => repository.save(draft(athleteId: 'other-athlete')),
      throwsStateError,
    );
    await firestore.collection('workoutInstances').doc('instance-1').update({
      'status': 'completed',
    });
    expect(() => repository.save(draft()), throwsStateError);
  });

  test('removes invalid local identity and reports a safe warning', () async {
    localStore.value = draft(athleteId: 'other-athlete');

    final result = await repository.load(
      instanceId: 'instance-1',
      athleteId: 'athlete-1',
      currentClientId: 'client-a',
    );

    expect(result.kind, WorkoutDraftRestoreKind.invalidLocal);
    expect(localStore.value, isNull);
    expect(result.message, contains('could not be read'));
  });

  test('clearLocal verifies ownership before deleting', () async {
    localStore.value = draft(athleteId: 'other-athlete');
    expect(
      () => repository.clearLocal(
        instanceId: 'instance-1',
        athleteId: 'athlete-1',
      ),
      throwsStateError,
    );

    localStore.value = draft();
    await repository.clearLocal(
      instanceId: 'instance-1',
      athleteId: 'athlete-1',
    );
    expect(localStore.value, isNull);
  });

  test('completion cleanup verifies the completed parent before deleting',
      () async {
    localStore.value = draft(athleteId: 'stale-athlete');
    await firestore.collection('workoutInstances').doc('instance-1').update({
      'status': 'completed',
    });

    await repository.clearLocalAfterCompletion(
      instanceId: 'instance-1',
      athleteId: 'athlete-1',
    );

    expect(localStore.value, isNull);
    expect(
      () => repository.clearLocalAfterCompletion(
        instanceId: 'instance-1',
        athleteId: 'other-athlete',
      ),
      throwsStateError,
    );
  });
}

class _FakeLocalStore implements WorkoutDraftLocalStore {
  WorkoutCompletionDraft? value;

  @override
  Future<void> delete(String instanceId, {int? throughEpoch}) async {
    if (throughEpoch == null || (value?.draftEpoch ?? 0) <= throughEpoch) {
      value = null;
    }
  }

  @override
  Future<WorkoutCompletionDraft?> read(String instanceId) async => value;

  @override
  Future<void> write(WorkoutCompletionDraft draft) async {
    value = draft;
  }
}
