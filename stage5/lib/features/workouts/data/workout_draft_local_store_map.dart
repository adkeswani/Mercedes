import 'dart:convert';

import 'package:stage5/features/workouts/data/workout_draft_local_store_contract.dart';
import 'package:stage5/features/workouts/domain/workout_completion_draft.dart';

const _legacyPrefix = 'mercedes.workoutCompletionDraft.';
const _epochPrefix = 'mercedes.workoutCompletionDraftEpoch.';

class MapWorkoutDraftLocalStore implements WorkoutDraftLocalStore {
  MapWorkoutDraftLocalStore(this.storage);

  final Map<String, String> storage;

  int? _epochOf(String key, String instanceId) {
    if (key == '$_legacyPrefix$instanceId') return 0;
    final prefix = '$_epochPrefix${Uri.encodeComponent(instanceId)}.';
    if (!key.startsWith(prefix)) return null;
    return int.tryParse(key.substring(prefix.length));
  }

  @override
  Future<WorkoutCompletionDraft?> read(String instanceId) async {
    String? selected;
    var highestEpoch = -1;
    for (final key in storage.keys) {
      final epoch = _epochOf(key, instanceId);
      if (epoch != null && epoch > highestEpoch) {
        highestEpoch = epoch;
        selected = key;
      }
    }
    if (selected == null) return null;
    final encoded = storage[selected];
    if (encoded == null) return null;
    final decoded = jsonDecode(encoded);
    if (decoded is! Map) {
      throw const FormatException('Local workout draft is invalid');
    }
    final draft =
        WorkoutCompletionDraft.fromMap(Map<String, dynamic>.from(decoded));
    if (draft.draftEpoch != highestEpoch) {
      throw const FormatException(
          'Local workout draft reset marker is invalid');
    }
    return draft;
  }

  @override
  Future<void> write(WorkoutCompletionDraft draft) async {
    final key = draft.draftEpoch == 0
        ? '$_legacyPrefix${draft.instanceId}'
        : '$_epochPrefix${Uri.encodeComponent(draft.instanceId)}.${draft.draftEpoch}';
    storage[key] = jsonEncode(draft.toLocalMap());
  }

  @override
  Future<void> delete(String instanceId, {int? throughEpoch}) async {
    for (final key in storage.keys.toList()) {
      final epoch = _epochOf(key, instanceId);
      if (epoch != null && (throughEpoch == null || epoch <= throughEpoch)) {
        storage.remove(key);
      }
    }
  }
}
