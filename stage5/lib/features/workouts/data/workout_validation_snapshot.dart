import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:stage5/features/workouts/domain/workout_block.dart';

/// Immutable generations keep validation within Firestore's 10/20-read rule
/// budgets. A predecessor receipt proves every pinned slot was checked before
/// the current draft or completed instance can reference the generation.
class WorkoutValidationSnapshot {
  WorkoutValidationSnapshot(this.firestore);

  final FirebaseFirestore firestore;

  Future<DocumentReference<Map<String, dynamic>>?> prepare({
    required String instanceId,
    required String athleteId,
    required String kind,
    required Map<String, dynamic> inputs,
    int? revision,
    String? clientId,
    String? completionToken,
    bool forceSnapshot = false,
  }) async {
    final instanceRef =
        firestore.collection('workoutInstances').doc(instanceId);
    final storedInstance = (await instanceRef.get()).data();
    _verifyOwnership(storedInstance, instanceId, athleteId);
    final instance = storedInstance!;
    if (kind != 'draft' && kind != 'completion') {
      throw ArgumentError('Unknown workout input generation kind');
    }
    if (kind == 'draft' && instance['status'] != 'scheduled') {
      throw StateError('Instance $instanceId must be scheduled');
    }
    if (instance['workoutTemplateId'] == null ||
        instance['workoutTemplateVersion'] == null) {
      return null;
    }
    final version = (await firestore
            .collection('workoutTemplates')
            .doc(instance['workoutTemplateId'] as String)
            .collection('workoutTemplateVersions')
            .doc('${instance['workoutTemplateVersion']}')
            .get())
        .data();
    if (version == null ||
        ((version['slotCount'] as int? ?? 0) <= 9 &&
            (!forceSnapshot ||
                version['storageFormat'] != 'typedWorkoutBlocksV1'))) {
      return null;
    }
    if (version['storageFormat'] != 'typedWorkoutBlocksV1' ||
        version['publishState'] != 'published') {
      throw StateError(
        'Workout input generation needs a published pinned version',
      );
    }
    final slots = (version['slots'] as List).cast<Map>();
    if (slots.length > maxExerciseSlotsPerWorkoutVersion ||
        inputs.length > maxExerciseSlotsPerWorkoutVersion ||
        inputs.keys.any((id) => !slots.any((slot) => slot['slotId'] == id))) {
      throw ArgumentError('Inputs must reference at most 50 pinned slots');
    }
    final snapshot = instanceRef.collection('validationSnapshots').doc();
    await snapshot.set({
      'kind': kind,
      'athleteId': athleteId,
      'workoutTemplateId': instance['workoutTemplateId'],
      'workoutTemplateVersion': instance['workoutTemplateVersion'],
      'slotCount': slots.length,
      'slotIds': inputs.keys.toList(),
      if (kind == 'draft') 'revision': revision,
      if (kind == 'draft') 'clientId': clientId,
      if (kind == 'completion') 'completionToken': completionToken,
    });
    for (var index = 0; index < slots.length; index++) {
      final id = slots[index]['slotId'] as String;
      final input = inputs[id];
      if (input != null) {
        final child = snapshot.collection('inputs').doc(id);
        final payload = Map<String, dynamic>.from(input as Map);
        if (kind == 'draft' && payload['climbingType'] == 'freeClimbing') {
          final rows = (payload.remove('freeRows') as List).cast<Map>();
          payload.remove('rowIds');
          payload['rowsStorageFormat'] = 'climbDocumentsV1';
          payload['rowCount'] = rows.length;
          await child.set({'slotOrder': index, 'value': payload});
          for (var order = 0; order < rows.length; order++) {
            final rowId = rows[order]['rowId'] as String;
            final batch = firestore.batch();
            batch.set(child.collection('climbs').doc(rowId), {
              ...Map<String, dynamic>.from(rows[order]),
              'order': order,
            });
            batch.set(child.collection('rowChecks').doc('$order'), {
              'index': order,
              'rowId': rowId,
            });
            await batch.commit();
          }
        } else {
          await child.set({'slotOrder': index, 'value': payload});
        }
      }
      await snapshot.collection('checks').doc('$index').set({'index': index});
    }
    return snapshot;
  }

  void _verifyOwnership(
    Map<String, dynamic>? instance,
    String instanceId,
    String athleteId,
  ) {
    if (instance == null || instance['athleteId'] != athleteId) {
      throw StateError('User $athleteId does not own instance $instanceId');
    }
  }

  Future<Map<String, dynamic>> read(
    DocumentReference<Map<String, dynamic>> instance,
    String snapshotId,
  ) async {
    final snapshot = instance.collection('validationSnapshots').doc(snapshotId);
    final header = (await snapshot.get()).data();
    if (header == null) {
      throw StateError('Missing workout input generation');
    }
    final inputs = <String, dynamic>{};
    for (final id in (header['slotIds'] as List).cast<String>()) {
      final child = snapshot.collection('inputs').doc(id);
      final stored = (await child.get()).data();
      if (stored == null) {
        throw StateError('Missing input for slot $id');
      }
      final payload = Map<String, dynamic>.from(stored['value'] as Map);
      if (header['kind'] == 'draft' &&
          payload['climbingType'] == 'freeClimbing' &&
          payload['rowsStorageFormat'] == 'climbDocumentsV1') {
        final rows = await child.collection('climbs').orderBy('order').get();
        if (rows.docs.length != payload['rowCount'] ||
            rows.docs.asMap().entries.any(
                  (entry) => entry.value.data()['order'] != entry.key,
                )) {
          throw StateError('Incomplete climbing draft rows');
        }
        payload
          ..remove('rowsStorageFormat')
          ..remove('rowCount')
          ..['freeRows'] = [
            for (final row in rows.docs)
              Map<String, dynamic>.from(row.data())..remove('order'),
          ];
      }
      inputs[id] = payload;
    }
    return inputs;
  }
}
