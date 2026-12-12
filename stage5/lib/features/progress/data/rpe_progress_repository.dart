import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:stage5/features/programs/data/program_repository.dart';
import 'package:stage5/features/programs/domain/program.dart';
import 'package:stage5/features/progress/domain/climbing_progress.dart';
import 'package:stage5/features/progress/domain/rpe_progress.dart';
import 'package:stage5/features/workouts/data/workout_instance_repository.dart';
import 'package:stage5/features/workouts/data/workout_template_repository.dart';

/// Reads overall workout effort without requiring any individual exercise data.
class RpeProgressRepository {
  RpeProgressRepository({
    required this.instances,
    required this.templates,
    required this.programs,
  });

  final WorkoutInstanceRepository instances;
  final WorkoutTemplateRepository templates;
  final ProgramRepository programs;

  Future<RpeProgressReport> load({
    required String athleteId,
    required ProgressRange range,
  }) async {
    final completions = await instances.getCompletedInRange(
      athleteId: athleteId,
      start: range.start,
      endExclusive: range.endExclusive,
    );
    final titles = <String, String>{};
    final programTitles = <String, String>{};
    final individualProgramIds = <String>{};
    final observations = <RpeObservation>[];
    final seen = <String>{};
    for (final instance in completions) {
      if (instance.athleteId != athleteId) {
        throw StateError('Progress must belong to the requested athlete');
      }
      if (!seen.add(instance.id) ||
          !instance.isCompleted ||
          instance.completedAt == null ||
          !range.contains(instance.completedAt!.toLocal())) {
        continue;
      }
      final templateId = instance.workoutTemplateId;
      if (!titles.containsKey(templateId)) {
        try {
          titles[templateId] = (await templates.getById(templateId))?.name ??
              'Workout title unavailable';
        } on FirebaseException catch (error) {
          if (error.code != 'permission-denied') {
            rethrow;
          }
          titles[templateId] = 'Workout title is not shared with you';
        }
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
          if (error.code != 'permission-denied') {
            rethrow;
          }
          programTitles[candidateId] =
              'Program details are not shared with you';
        }
      }
      final programId = progressProgramId(
        instance,
        isIndividualWorkouts: individualProgramIds.contains(instance.programId),
      );
      observations.add(
        RpeObservation(
          athleteId: athleteId,
          instanceId: instance.id,
          date: instance.completedAt!.toLocal(),
          rpe: instance.rpe,
          workoutName: titles[templateId]!,
          workoutType: instance.workoutType,
          programLabel: programId == null
              ? 'Independent workout'
              : programTitles[programId]!,
          templateId: templateId,
          version: instance.workoutTemplateVersion,
        ),
      );
    }
    return RpeProgressReport(range, observations);
  }
}
