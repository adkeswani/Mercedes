import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/programs/presentation/program_providers.dart';
import 'package:stage5/features/progress/data/rpe_progress_repository.dart';
import 'package:stage5/features/progress/domain/climbing_progress.dart';
import 'package:stage5/features/progress/domain/rpe_progress.dart';
import 'package:stage5/features/workouts/presentation/workout_instance_providers.dart';
import 'package:stage5/features/workouts/presentation/workout_providers.dart';

final rpeProgressRepositoryProvider = Provider<RpeProgressRepository>(
  (ref) => RpeProgressRepository(
    instances: ref.watch(workoutInstanceRepositoryProvider),
    templates: ref.watch(workoutTemplateRepositoryProvider),
    programs: ref.watch(programRepositoryProvider),
  ),
);

final rpeProgressProvider = FutureProvider.autoDispose
    .family<RpeProgressReport, ProgressRange>((ref, range) {
  final user = ref.watch(authStateProvider).value;
  if (user == null) {
    throw StateError('Sign in to view your RPE progress.');
  }
  return ref.watch(rpeProgressRepositoryProvider).load(
        athleteId: user.uid,
        range: range,
      );
});
