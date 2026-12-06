import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import 'package:stage5/features/workouts/data/workout_draft_local_store.dart';
import 'package:stage5/features/workouts/data/workout_validation_snapshot.dart';
import 'package:stage5/features/workouts/domain/climbing.dart';
import 'package:stage5/features/workouts/domain/climbing_completion_input.dart';
import 'package:stage5/features/workouts/domain/activity_recording_input.dart';
import 'package:stage5/features/workouts/domain/workout_completion_draft.dart';
import 'package:stage5/features/workouts/domain/workout_instance.dart';

enum WorkoutDraftSaveStatus { saved, offline, conflict }

class _ConcurrentDraftRead implements Exception {}

class WorkoutDraftSaveResult {
  const WorkoutDraftSaveResult(this.status, {this.authoritativeDraft});

  final WorkoutDraftSaveStatus status;
  final WorkoutCompletionDraft? authoritativeDraft;
}

class WorkoutDraftSaveAttemptDecision {
  const WorkoutDraftSaveAttemptDecision({
    required this.shouldWrite,
    required this.result,
  });

  final bool shouldWrite;
  final WorkoutDraftSaveResult result;
}

WorkoutDraftSaveAttemptDecision decideWorkoutDraftSaveAttempt({
  required WorkoutCompletionDraft draft,
  required WorkoutCompletionDraft? server,
}) {
  if (server == null || server.revision < draft.revision) {
    return const WorkoutDraftSaveAttemptDecision(
      shouldWrite: true,
      result: WorkoutDraftSaveResult(WorkoutDraftSaveStatus.saved),
    );
  }
  final conflict = server.clientId != draft.clientId;
  return WorkoutDraftSaveAttemptDecision(
    shouldWrite: false,
    result: WorkoutDraftSaveResult(
      conflict ? WorkoutDraftSaveStatus.conflict : WorkoutDraftSaveStatus.saved,
      authoritativeDraft: server,
    ),
  );
}

class WorkoutCompletionDraftRepository {
  @visibleForTesting
  static void Function(Map<String, Object?> event)? diagnosticObserver;

  WorkoutCompletionDraftRepository({
    FirebaseFirestore? firestore,
    WorkoutDraftLocalStore? localStore,
    this.onDiagnostic,
  })  : _firestore = firestore ?? FirebaseFirestore.instance,
        _localStore = localStore ?? createWorkoutDraftLocalStore();

  final FirebaseFirestore _firestore;
  final WorkoutDraftLocalStore _localStore;

  @visibleForTesting
  final void Function(Map<String, Object?> event)? onDiagnostic;
  int _diagnosticOperation = 0;

  void _diagnose(
    int operation,
    String phase,
    String instanceId, {
    WorkoutCompletionDraft? draft,
    WorkoutCompletionDraft? server,
    String? currentClientId,
    int? transactionAttempt,
    WorkoutDraftSaveStatus? status,
  }) {
    final event = <String, Object?>{
      'repositoryId': identityHashCode(this),
      'operation': operation,
      'phase': phase,
      'workoutId': instanceId,
      if (draft != null) 'clientId': draft.clientId,
      if (draft != null) 'revision': draft.revision,
      if (server != null) 'serverClientId': server.clientId,
      if (server != null) 'serverRevision': server.revision,
      if (currentClientId != null) 'currentClientId': currentClientId,
      if (transactionAttempt != null) 'transactionAttempt': transactionAttempt,
      if (status != null) 'status': status.name,
    };
    onDiagnostic?.call(event);
    diagnosticObserver?.call(event);
  }

  DocumentReference<Map<String, dynamic>> _instance(String instanceId) =>
      _firestore.collection('workoutInstances').doc(instanceId);

  DocumentReference<Map<String, dynamic>> _draft(String instanceId) =>
      _instance(instanceId).collection('completionDrafts').doc('current');

  Stream<bool> watchHasSavedDraft({
    required String instanceId,
    required String athleteId,
  }) async* {
    final local = await _localStore.read(instanceId);
    final epoch =
        (await _instance(instanceId).get()).data()?['draftEpoch'] as int? ?? 0;
    if (local != null) {
      _verifyIdentity(local, instanceId, athleteId);
      yield local.draftEpoch == epoch;
    }
    await for (final snapshot in _draft(instanceId).snapshots()) {
      final data = snapshot.data();
      if (data != null) {
        _verifyIdentity(
          WorkoutCompletionDraft.fromMap(data),
          instanceId,
          athleteId,
        );
      }
      yield data != null || (local != null && local.draftEpoch == epoch);
    }
  }

  Future<WorkoutCompletionDraft?> _readServerDraft(
    Transaction transaction,
    DocumentSnapshot<Map<String, dynamic>> snapshot,
  ) async {
    final data = snapshot.data();
    if (!snapshot.exists || data == null) return null;
    final acknowledged =
        _acknowledgedDrafts[snapshot.reference.parent.parent!.id];
    if (acknowledged != null &&
        acknowledged.revision == data['revision'] &&
        acknowledged.clientId == data['clientId']) {
      return WorkoutCompletionDraft.fromMap(acknowledged.toMap());
    }
    final inputSnapshotId = data['inputSnapshotId'];
    if (inputSnapshotId is String) {
      final inputs = await WorkoutValidationSnapshot(_firestore)
          .read(snapshot.reference.parent.parent!, inputSnapshotId);
      return WorkoutCompletionDraft.fromMap({...data, 'slotInputs': inputs});
    }
    final ids = data['climbingSlotIds'];
    if (ids == null) return WorkoutCompletionDraft.fromMap(data);
    if (ids is! List ||
        ids.length > 9 ||
        ids.toSet().length != ids.length ||
        ids.any((id) => id is! String || id.isEmpty || id.contains('/'))) {
      throw const FormatException('Invalid climbing draft slot manifest');
    }
    final inputs = Map<String, dynamic>.from(data['slotInputs'] as Map);
    for (final id in ids.cast<String>()) {
      final child = await transaction.get(
        snapshot.reference.collection('climbingInputs').doc(id),
      );
      final input = child.data();
      if (!child.exists ||
          input == null ||
          input['revision'] != data['revision'] ||
          input['clientId'] != data['clientId'] ||
          inputs.containsKey(id)) {
        throw const FormatException('Incomplete climbing draft generation');
      }
      inputs[id] = Map<String, dynamic>.from(input)
        ..remove('slotOrder')
        ..remove('revision')
        ..remove('clientId')
        ..remove('serverUpdatedAt');
      if (input['rowsStorageFormat'] == 'climbDocumentsV1') {
        // Client transactions cannot query; the header revision fences this
        // discovery query and each returned row is then read transactionally.
        final rows =
            await child.reference.collection('climbs').orderBy('order').get();
        if (rows.docs.length != input['rowCount']) {
          await _checkDraftReadRevision(snapshot, data);
          throw const FormatException(
              'Climbing draft changed while loading; retry');
        }
        final hydrated = <Map<String, dynamic>>[];
        for (final row in rows.docs) {
          final stored = (await transaction.get(row.reference)).data();
          if (stored == null ||
              stored['rowId'] != row.id ||
              stored['revision'] is! int ||
              (stored['revision'] as int) > (data['revision'] as int)) {
            await _checkDraftReadRevision(snapshot, data);
            throw const FormatException('Incomplete climbing draft rows');
          }
          if (stored['order'] != hydrated.length) {
            await _checkDraftReadRevision(snapshot, data);
            throw const FormatException('Invalid climbing draft row order');
          }
          hydrated.add(Map<String, dynamic>.from(stored)
            ..remove('order')
            ..remove('revision')
            ..remove('clientId'));
        }
        inputs[id]
          ..remove('rowsStorageFormat')
          ..remove('rowCount')
          ..['freeRows'] = hydrated;
      }
    }
    final draft =
        WorkoutCompletionDraft.fromMap({...data, 'slotInputs': inputs});
    _acknowledgedDrafts[draft.instanceId] =
        WorkoutCompletionDraft.fromMap(draft.toMap());
    return draft;
  }

  final _acknowledgedDrafts = <String, WorkoutCompletionDraft>{};

  Future<void> _checkDraftReadRevision(
    DocumentSnapshot<Map<String, dynamic>> snapshot,
    Map<String, dynamic> data,
  ) async {
    final latest = (await snapshot.reference.get()).data();
    if (latest?['revision'] != data['revision'] ||
        latest?['clientId'] != data['clientId']) {
      throw _ConcurrentDraftRead();
    }
  }

  Future<T> _runDraftTransaction<T>(
    Future<T> Function(Transaction) operation,
  ) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        return await _firestore.runTransaction(operation);
      } on _ConcurrentDraftRead {
        if (attempt == 2) {
          throw StateError('Saved progress changed while loading. Retry.');
        }
      }
    }
    throw StateError('Could not read saved progress');
  }

  Future<WorkoutDraftRestoreResult> load({
    required String instanceId,
    required String athleteId,
    required String currentClientId,
  }) async {
    final operation = ++_diagnosticOperation;
    _diagnose(operation, 'load-start', instanceId,
        currentClientId: currentClientId);
    if (currentClientId.isEmpty) {
      throw StateError('A workout draft client ID is required');
    }
    WorkoutCompletionDraft? local;
    var invalidLocal = false;
    try {
      local = await _localStore.read(instanceId);
      if (local != null) {
        _verifyIdentity(local, instanceId, athleteId);
      }
    } on FormatException {
      invalidLocal = true;
      local = null;
    } on StateError {
      invalidLocal = true;
      local = null;
    }
    _diagnose(operation, 'load-local-read', instanceId,
        draft: local, currentClientId: currentClientId);

    Map<String, dynamic>? instanceData;
    try {
      final instance = await _instance(instanceId).get();
      _verifyInstance(instance, instanceId, athleteId);
      instanceData = instance.data()!;
    } on FirebaseException {
      if (local != null) {
        return WorkoutDraftRestoreResult(
          kind: WorkoutDraftRestoreKind.local,
          draft: local,
          message: 'Restored offline progress saved on this device.',
          deviceOnly: true,
        );
      }
      rethrow;
    }

    WorkoutCompletionDraft? server;
    final epoch = instanceData['draftEpoch'] as int? ?? 0;
    if (invalidLocal) {
      await _localStore.delete(instanceId, throughEpoch: epoch);
    }
    if (local != null && local.draftEpoch != epoch) {
      await clearLocal(
          instanceId: instanceId,
          athleteId: athleteId,
          throughEpoch: local.draftEpoch);
      local = null;
    }
    try {
      server = await _runDraftTransaction((transaction) async {
        final snapshot = await transaction.get(_draft(instanceId));
        return _readServerDraft(transaction, snapshot);
      });
      if (server != null) {
        _verifyIdentity(server, instanceId, athleteId);
      }
    } on FirebaseException {
      if (local != null) {
        return WorkoutDraftRestoreResult(
          kind: WorkoutDraftRestoreKind.local,
          draft: local,
          message: 'Restored offline progress saved on this device.',
          deviceOnly: true,
        );
      }
      rethrow;
    }
    _diagnose(operation, 'load-server-read', instanceId,
        draft: local, server: server, currentClientId: currentClientId);
    if (server == null && local == null && !invalidLocal) {
      return WorkoutDraftRestoreResult(
          kind: WorkoutDraftRestoreKind.none, draftEpoch: epoch);
    }

    final result = reconcileWorkoutDrafts(
      local: local,
      server: server,
      currentClientId: currentClientId,
    );
    final selected = result.draft;
    if (selected != null) {
      verifyWorkoutVersion(
        instance: instanceData,
        templateId: selected.workoutTemplateId,
        version: selected.workoutTemplateVersion,
      );
    }
    _diagnose(operation, 'load-selected', instanceId,
        draft: selected, server: server, currentClientId: currentClientId);
    if (selected != null &&
        (local == null || compareWorkoutDrafts(selected, local) != 0)) {
      await _localStore.write(selected);
    }
    if (invalidLocal) {
      return WorkoutDraftRestoreResult(
        kind: WorkoutDraftRestoreKind.invalidLocal,
        draftEpoch: epoch,
        draft: selected,
        message: selected == null
            ? 'Saved progress on this device could not be read and was removed. Please enter your results again.'
            : 'Saved progress on this device could not be read. Progress saved to your account was restored.',
      );
    }
    if (local != null &&
        (server == null || compareWorkoutDrafts(local, server) > 0)) {
      _diagnose(operation, 'load-sync-local', instanceId,
          draft: local, server: server, currentClientId: currentClientId);
      final synchronized = await save(local);
      if (synchronized.status == WorkoutDraftSaveStatus.conflict &&
          synchronized.authoritativeDraft != null) {
        return WorkoutDraftRestoreResult(
          kind: WorkoutDraftRestoreKind.conflict,
          draft: synchronized.authoritativeDraft,
          message:
              'Another tab saved newer progress. That progress was restored.',
        );
      }
      final authoritative = synchronized.authoritativeDraft;
      if (synchronized.status == WorkoutDraftSaveStatus.saved &&
          authoritative != null &&
          authoritative.clientId == currentClientId &&
          compareWorkoutDrafts(authoritative, local) > 0) {
        return WorkoutDraftRestoreResult(
          kind: WorkoutDraftRestoreKind.server,
          draft: authoritative,
          message: 'Restored saved workout progress.',
        );
      }
      return WorkoutDraftRestoreResult(
        kind: WorkoutDraftRestoreKind.local,
        draft: local,
        message: synchronized.status == WorkoutDraftSaveStatus.offline
            ? 'Restored offline progress saved on this device.'
            : 'Restored device progress and synced it.',
        deviceOnly: synchronized.status == WorkoutDraftSaveStatus.offline,
      );
    }
    return result;
  }

  Future<WorkoutDraftSaveResult> save(
    WorkoutCompletionDraft draft,
  ) async {
    final operation = ++_diagnosticOperation;
    _diagnose(operation, 'save-start', draft.instanceId, draft: draft);
    draft.validate();
    await _localStore.write(draft);
    _diagnose(operation, 'save-local-written', draft.instanceId, draft: draft);
    try {
      final validationSnapshot =
          await WorkoutValidationSnapshot(_firestore).prepare(
        instanceId: draft.instanceId,
        athleteId: draft.athleteId,
        kind: 'draft',
        inputs: {
          for (final entry in draft.slotInputs.entries)
            entry.key: entry.value.containsKey('climbingType')
                ? encodeClimbingInput(entry.value)
                : encodeActivityInput(entry.value),
        },
        revision: draft.revision,
        clientId: draft.clientId,
        forceSnapshot: draft.draftEpoch > 0,
      );
      var transactionAttempt = 0;
      final result = await _runDraftTransaction<WorkoutDraftSaveResult>((
        transaction,
      ) async {
        transactionAttempt++;
        _diagnose(operation, 'transaction-start', draft.instanceId,
            draft: draft, transactionAttempt: transactionAttempt);
        final instanceSnapshot = await transaction.get(
          _instance(draft.instanceId),
        );
        _verifyInstance(
          instanceSnapshot,
          draft.instanceId,
          draft.athleteId,
        );
        if (draft.draftEpoch !=
            (instanceSnapshot.data()!['draftEpoch'] as int? ?? 0)) {
          throw StateError(
              'Workout progress was discarded. Reopen the workout.');
        }
        verifyWorkoutVersion(
          instance: instanceSnapshot.data()!,
          templateId: draft.workoutTemplateId,
          version: draft.workoutTemplateVersion,
        );
        final draftRef = _draft(draft.instanceId);
        final serverSnapshot = await transaction.get(draftRef);
        final server = await _readServerDraft(transaction, serverSnapshot);
        if (server != null) {
          _verifyIdentity(server, draft.instanceId, draft.athleteId);
        }
        final decision = decideWorkoutDraftSaveAttempt(
          draft: draft,
          server: server,
        );
        _diagnose(operation, 'transaction-decision', draft.instanceId,
            draft: draft,
            server: server,
            transactionAttempt: transactionAttempt,
            status: decision.result.status);
        if (!decision.shouldWrite) {
          return decision.result;
        }
        if (validationSnapshot != null) {
          final head = (await transaction.get(validationSnapshot)).data()!;
          verifyWorkoutVersion(
            instance: instanceSnapshot.data()!,
            templateId: head['workoutTemplateId'] as String,
            version: head['workoutTemplateVersion'] as int,
          );
          transaction.set(draftRef, {
            ...draft.toMap(includeServerTimestamp: true),
            'slotInputs': <String, dynamic>{},
            'inputSnapshotId': validationSnapshot.id,
            'snapshotSlotIds': draft.slotInputs.keys.toList(),
            'climbingSlotIds': <String>[],
            if (serverSnapshot.data()?['climbRowsStorageFormat'] ==
                'climbDocumentsV1')
              'climbRowsStorageFormat': 'climbDocumentsV1',
          });
          return decision.result;
        }
        final climbing = {
          for (final entry in draft.slotInputs.entries)
            if (entry.value.containsKey('climbingType'))
              entry.key: encodeClimbingInput(entry.value),
        };
        final slotOrders = <String, int>{};
        if (climbing.isNotEmpty) {
          final instance = instanceSnapshot.data()!;
          final version = (await transaction.get(
            _firestore
                .collection('workoutTemplates')
                .doc(instance['workoutTemplateId'] as String)
                .collection('workoutTemplateVersions')
                .doc('${instance['workoutTemplateVersion']}'),
          ))
              .data();
          if (version == null ||
              version['storageFormat'] != 'typedWorkoutBlocksV1' ||
              version['publishState'] != 'published') {
            throw const FormatException(
                'Climbing draft needs a pinned workout');
          }
          final slots = version['slots'] as List;
          final blocks = version['blocks'] as List;
          for (final entry in climbing.entries) {
            final order = slots.indexWhere((s) => s['slotId'] == entry.key);
            if (order < 0) {
              throw const FormatException('Unknown climbing draft slot');
            }
            final block = blocks[slots[order]['blockSortOrder'] as int] as Map;
            if (block['type'] != entry.value['climbingType']) {
              throw const FormatException('Climbing draft type changed');
            }
            if (block['type'] == 'climbingCircuit') {
              validateClimbingRowManifest(
                entry.value['rowIds'],
                (block['rowIds'] as List).cast<String>(),
              );
            }
            slotOrders[entry.key] = order;
          }
        }
        final previousIds =
            serverSnapshot.data()?['climbingSlotIds'] as List? ?? const [];
        for (final id in previousIds.cast<String>()) {
          if (!climbing.containsKey(id)) {
            transaction.delete(draftRef.collection('climbingInputs').doc(id));
          }
        }
        for (final entry in climbing.entries) {
          final childRef = draftRef.collection('climbingInputs').doc(entry.key);
          final payload = Map<String, dynamic>.from(entry.value);
          if (payload['climbingType'] == 'freeClimbing') {
            final rows = (payload.remove('freeRows') as List)
                .cast<Map<String, dynamic>>();
            payload.remove('rowIds');
            payload['rowsStorageFormat'] = 'climbDocumentsV1';
            payload['rowCount'] = rows.length;
            final previous = serverSnapshot.data()?['climbRowsStorageFormat'] ==
                    'climbDocumentsV1'
                ? (server?.slotInputs[entry.key]?['freeRows'] as List? ?? [])
                : [];
            final oldRows = {
              for (var i = 0; i < previous.length; i++)
                (previous[i] as Map)['rowId'] as String: {
                  ...Map<String, dynamic>.from(previous[i] as Map),
                  'order': i,
                },
            };
            final newIds = rows.map((row) => row['rowId']).toSet();
            for (final id in oldRows.keys) {
              if (!newIds.contains(id)) {
                transaction.delete(childRef.collection('climbs').doc(id));
              }
            }
            for (var i = 0; i < rows.length; i++) {
              final row = {...rows[i], 'order': i};
              if (!mapEquals(oldRows[row['rowId']], row)) {
                transaction.set(
                  childRef.collection('climbs').doc(row['rowId'] as String),
                  {
                    ...row,
                    'revision': draft.revision,
                    'clientId': draft.clientId
                  },
                );
              }
            }
          }
          transaction.set(
            childRef,
            {
              ...payload,
              'slotOrder': slotOrders[entry.key],
              'revision': draft.revision,
              'clientId': draft.clientId,
              'serverUpdatedAt': FieldValue.serverTimestamp(),
            },
          );
        }
        final data = draft.toMap(includeServerTimestamp: true);
        if (climbing.isNotEmpty || previousIds.isNotEmpty) {
          data['climbRowsStorageFormat'] = 'climbDocumentsV1';
          data['climbingSlotIds'] = climbing.keys.toList();
          data['slotInputs'] = {
            for (final entry in draft.slotInputs.entries)
              if (!climbing.containsKey(entry.key))
                entry.key: encodeActivityInput(entry.value),
          };
        }
        transaction.set(draftRef, data);
        return decision.result;
      });
      final authoritative = result.authoritativeDraft;
      if (result.status == WorkoutDraftSaveStatus.saved) {
        final acknowledged = authoritative ?? draft;
        _acknowledgedDrafts[draft.instanceId] =
            WorkoutCompletionDraft.fromMap(acknowledged.toMap());
      }
      _diagnose(operation, 'save-result', draft.instanceId,
          draft: draft, server: authoritative, status: result.status);
      if (authoritative != null) {
        await _localStore.write(authoritative);
        _diagnose(
            operation, 'save-authoritative-local-written', draft.instanceId,
            draft: draft, server: authoritative, status: result.status);
      }
      _diagnose(operation, 'save-return', draft.instanceId,
          draft: draft, server: authoritative, status: result.status);
      return result;
    } on FirebaseException {
      _diagnose(operation, 'save-return', draft.instanceId,
          draft: draft, status: WorkoutDraftSaveStatus.offline);
      return const WorkoutDraftSaveResult(WorkoutDraftSaveStatus.offline);
    }
  }

  Future<void> clearLocal({
    required String instanceId,
    required String athleteId,
    int? throughEpoch,
  }) async {
    final local = await _localStore.read(instanceId);
    if (local != null) {
      _verifyIdentity(local, instanceId, athleteId);
    }
    await _localStore.delete(instanceId, throughEpoch: throughEpoch);
  }

  Future<void> discard({
    required String instanceId,
    required String athleteId,
    required int expectedRevision,
    required int expectedEpoch,
  }) async {
    final local = await _localStore.read(instanceId);
    if (local != null) {
      _verifyIdentity(local, instanceId, athleteId);
      if (local.revision > expectedRevision) {
        throw StateError('Newer workout progress must be reviewed first');
      }
    }
    await _runDraftTransaction<void>((transaction) async {
      final instance = await transaction.get(_instance(instanceId));
      _verifyInstance(instance, instanceId, athleteId);
      final epoch = instance.data()!['draftEpoch'] as int? ?? 0;
      if (epoch != expectedEpoch) {
        throw StateError(
            'Workout progress was already discarded. Reopen the workout.');
      }
      final snapshot = await transaction.get(_draft(instanceId));
      final data = snapshot.data();
      if (data != null) {
        _verifyIdentity(
            WorkoutCompletionDraft.fromMap(data), instanceId, athleteId);
        if ((data['revision'] as int) > expectedRevision) {
          throw StateError('Newer workout progress must be reviewed first');
        }
        transaction.delete(snapshot.reference);
      }
      transaction.update(instance.reference, {'draftEpoch': epoch + 1});
    });
    await clearLocal(
        instanceId: instanceId,
        athleteId: athleteId,
        throughEpoch: expectedEpoch);
    _acknowledgedDrafts.remove(instanceId);
  }

  Future<void> clearLocalAfterCompletion({
    required String instanceId,
    required String athleteId,
  }) async {
    final snapshot = await _instance(instanceId).get();
    if (!snapshot.exists || snapshot.data() == null) {
      throw StateError('Instance $instanceId not found');
    }
    final data = snapshot.data()!;
    if (data['athleteId'] != athleteId) {
      throw StateError('User $athleteId does not own instance $instanceId');
    }
    if (data['status'] != 'completed') {
      throw StateError('Instance $instanceId must be completed');
    }
    await _localStore.delete(instanceId);
    _acknowledgedDrafts.remove(instanceId);
  }

  void _verifyInstance(
    DocumentSnapshot<Map<String, dynamic>> snapshot,
    String instanceId,
    String athleteId,
  ) {
    if (!snapshot.exists || snapshot.data() == null) {
      throw StateError('Instance $instanceId not found');
    }
    final data = snapshot.data()!;
    if (data['athleteId'] != athleteId) {
      throw StateError('User $athleteId does not own instance $instanceId');
    }
    if (data['status'] != 'scheduled') {
      throw StateError('Instance $instanceId must be scheduled');
    }
  }

  void _verifyIdentity(
    WorkoutCompletionDraft draft,
    String instanceId,
    String athleteId,
  ) {
    if (draft.instanceId != instanceId || draft.athleteId != athleteId) {
      throw StateError('Workout draft identity does not match');
    }
  }
}
