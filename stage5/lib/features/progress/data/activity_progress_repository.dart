import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:stage5/features/progress/domain/activity_progress.dart';
import 'package:stage5/features/progress/domain/climbing_progress.dart';
import 'package:stage5/features/programs/data/program_repository.dart';
import 'package:stage5/features/programs/domain/program.dart';
import 'package:stage5/features/workouts/data/workout_instance_repository.dart';
import 'package:stage5/features/workouts/data/workout_template_repository.dart';
import 'package:stage5/features/workouts/domain/workout_template.dart';

class ActivityProgressRepository {
  ActivityProgressRepository({
    required this.instances,
    required this.templates,
    required this.programs,
  });
  final WorkoutInstanceRepository instances;
  final WorkoutTemplateRepository templates;
  final ProgramRepository programs;

  Future<ActivityProgressReport> load({
    required String athleteId,
    required ProgressRange range,
  }) async {
    final completions = await instances.getCompletedInRange(
      athleteId: athleteId,
      start: range.start,
      endExclusive: range.endExclusive,
    );
    final versions = <(String, int), WorkoutTemplateVersion>{};
    final titles = <String, String>{};
    final programTitles = <String, String>{};
    final individualProgramIds = <String>{};
    final seen = <String>{};
    final observations = <ActivityObservation>[];
    for (final instance in completions) {
      if (instance.athleteId != athleteId) {
        throw StateError(
            'Exercise progress must belong to the requested athlete');
      }
      if (!seen.add(instance.id)) continue;
      final key = (instance.workoutTemplateId, instance.workoutTemplateVersion);
      if (!versions.containsKey(key)) {
        final version = await templates.getVersion(key.$1, key.$2);
        if (version == null) {
          throw StateError(
              'Pinned workout ${key.$1} version ${key.$2} is unavailable');
        }
        versions[key] = version;
      }
      if (!titles.containsKey(key.$1)) {
        titles[key.$1] = (await templates.getById(key.$1))?.name ??
            'Workout title unavailable';
      }
      final candidateId = progressProgramId(instance) ??
          (instance.programId == Program.individualWorkoutsId(athleteId)
              ? instance.programId
              : null);
      if (candidateId != null && !programTitles.containsKey(candidateId)) {
        try {
          final program = await programs.getById(candidateId);
          if (program?.isIndividualWorkouts == true &&
              program?.ownerId == athleteId) {
            individualProgramIds.add(candidateId);
          }
          programTitles[candidateId] =
              program?.schedulingLabel ?? 'Program details unavailable';
        } on FirebaseException catch (error) {
          if (error.code != 'permission-denied') rethrow;
          programTitles[candidateId] =
              'Program details are not shared with you';
        }
      }
      final isIndividual = individualProgramIds.contains(instance.programId);
      final programId = progressProgramId(
        instance,
        isIndividualWorkouts: isIndividual,
      );
      observations.addAll(ActivityObservation.fromWorkout(
        instance,
        versions[key]!,
        workoutName: titles[key.$1]!,
        programName: programId == null ? null : programTitles[programId],
        isIndividualWorkouts: isIndividual,
      ));
    }
    observations.sort((a, b) {
      final time = a.date.compareTo(b.date);
      if (time != 0) return time;
      final instance = a.instance.id.compareTo(b.instance.id);
      if (instance != 0) return instance;
      final slot = a.slot.slotId.compareTo(b.slot.slotId);
      if (slot != 0) return slot;
      return (a.setIndex ?? -1).compareTo(b.setIndex ?? -1);
    });
    return ActivityProgressReport(range, observations);
  }
}
