import 'package:stage5/features/progress/domain/climbing_progress.dart';
import 'package:stage5/features/workouts/domain/workout_block.dart';
import 'package:stage5/features/workouts/domain/workout_instance.dart';
import 'package:stage5/features/workouts/domain/workout_template.dart';

typedef ActivitySelectionKey = (String, String?, String, int, String);

enum ActivityMetric {
  reps('Reps'),
  weight('Weight (lb)'),
  duration('Duration (seconds)');

  const ActivityMetric(this.label);
  final String label;

  int? value(ActivityObservation observation) => switch (this) {
        reps => observation.setResult?.reps ?? observation.actual?.reps,
        weight => observation.setResult?.weight ?? observation.actual?.weight,
        duration => observation.actual?.durationSeconds,
      };
}

class ActivityObservation {
  const ActivityObservation({
    required this.instance,
    required this.slot,
    required this.block,
    required this.workoutName,
    required this.programName,
    required this.actual,
    this.setIndex,
    this.isIndividualWorkouts = false,
  });

  final WorkoutInstance instance;
  final ExerciseSlot slot;
  final WorkoutBlock block;
  final String workoutName;
  final String? programName;
  final bool isIndividualWorkouts;
  String? get programId => progressProgramId(
        instance,
        isIndividualWorkouts: isIndividualWorkouts,
      );
  final ExerciseActual? actual;
  final int? setIndex;
  ExerciseSetActual? get setResult =>
      setIndex == null ? null : actual!.setResults![setIndex!];
  String get recordingLabel => setIndex == null
      ? (actual?.reps != null
          ? 'Recorded together (individual sets were not recorded)'
          : '')
      : 'Set ${setIndex! + 1}';

  DateTime get date => instance.completedAt!.toLocal();
  String get name => slot.exerciseName ?? 'Exercise';
  String get programLabel => programId == null
      ? 'Independent workouts'
      : programName ?? 'Program details unavailable';
  String get sourceLabel => '$programLabel / $workoutName / $name';
  ActivitySelectionKey get selectionKey => (
        instance.athleteId,
        programId,
        instance.workoutTemplateId,
        instance.workoutTemplateVersion,
        slot.slotId,
      );

  static List<ActivityObservation> fromWorkout(
    WorkoutInstance instance,
    WorkoutTemplateVersion version, {
    required String workoutName,
    String? programName,
    bool isIndividualWorkouts = false,
  }) {
    if (!instance.isCompleted) return [];
    if (instance.completedAt == null ||
        instance.workoutTemplateVersion != version.versionNumber) {
      throw StateError('Exercise progress requires a completed pinned workout');
    }
    final observations = <ActivityObservation>[];
    for (final block in version.blocks) {
      if (block is ClimbingRouteBlock ||
          block is ClimbingCircuitBlock ||
          block is FreeClimbingBlock) {
        continue;
      }
      for (final slot in block.slots) {
        final actual = instance.actualsBySlot[slot.slotId];
        if (actual != null) {
          if (actual.exerciseId != slot.exerciseId) {
            throw StateError('Activity result does not match its pinned slot');
          }
          actual.validateForBlock(block, slot: slot);
        }
        for (var i = 0; i < (actual?.setResults?.length ?? 1); i++) {
          observations.add(ActivityObservation(
            instance: instance,
            slot: slot,
            block: block,
            workoutName: workoutName,
            programName: programName,
            isIndividualWorkouts: isIndividualWorkouts,
            actual: actual,
            setIndex: actual?.setResults == null ? null : i,
          ));
        }
      }
    }
    return observations;
  }
}

class ActivityProgressReport {
  ActivityProgressReport(this.range, Iterable<ActivityObservation> source)
      : observations =
            List.unmodifiable(source.where((o) => range.contains(o.date)));

  final ProgressRange range;
  final List<ActivityObservation> observations;

  List<ActivityObservation> selected(Set<ActivitySelectionKey> keys) =>
      observations.where((o) => keys.contains(o.selectionKey)).toList();

  Map<ActivitySelectionKey, ActivityObservation> get activities => {
        for (final observation in observations)
          observation.selectionKey: observation,
      };
}
