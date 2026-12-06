import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:stage5/core/user_facing_error.dart';
import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/exercises/domain/exercise_template.dart';
import 'package:stage5/features/exercises/presentation/exercise_media_widgets.dart';
import 'package:stage5/features/exercises/presentation/exercise_providers.dart';

/// Read-only detail view for an exercise template.
///
/// Shows the exercise's description and instructions, and embeds a YouTube
/// player when [ExerciseTemplate.videoUrl] is a recognized YouTube link.
/// Non-YouTube URLs fall back to an "Open link" button. The same view is used
/// by everyone (coaches and athletes); an Edit action is only shown to the
/// exercise's creator.
class ExerciseDetailScreen extends ConsumerWidget {
  const ExerciseDetailScreen({
    required this.exerciseId,
    this.versionNumber,
    super.key,
  });

  final String exerciseId;
  final int? versionNumber;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(exerciseTemplateRepositoryProvider);
    final currentUid = ref.watch(authStateProvider).value?.uid;

    return Scaffold(
      appBar: AppBar(title: const Text('Instructions')),
      body: FutureBuilder<ExerciseTemplate?>(
        future: versionNumber == null
            ? repo.getById(exerciseId)
            : repo.getByIdIncludingDeleted(
                exerciseId,
                versionNumber: versionNumber,
              ),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(
                child: Text(userFacingError(snapshot.error!,
                    stackTrace: snapshot.stackTrace,
                    fallback:
                        'Could not load instructions. Please try again.')));
          }
          final exercise = snapshot.data;
          if (exercise == null) {
            return const Center(child: Text('Instructions not found'));
          }
          return _ExerciseDetailBody(
            exercise: exercise,
            canEdit: currentUid != null && exercise.createdBy == currentUid,
          );
        },
      ),
    );
  }
}

class _ExerciseDetailBody extends StatelessWidget {
  const _ExerciseDetailBody({required this.exercise, required this.canEdit});

  final ExerciseTemplate exercise;
  final bool canEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final videoUrl = exercise.videoUrl;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(exercise.name, style: theme.textTheme.headlineSmall),
            ),
            if (canEdit)
              IconButton(
                icon: const Icon(Icons.edit),
                tooltip: 'Edit instructions',
                onPressed: () => context.push('/exercises/${exercise.id}/edit'),
              ),
          ],
        ),
        const SizedBox(height: 16),
        if (videoUrl != null && videoUrl.trim().isNotEmpty) ...[
          Text('Video', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          ExerciseVideoPreview(url: videoUrl.trim()),
          const SizedBox(height: 24),
        ],
        Text('Description', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(exercise.description, style: theme.textTheme.bodyMedium),
        const SizedBox(height: 24),
        Text('Instructions', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(exercise.instructions, style: theme.textTheme.bodyMedium),
      ],
    );
  }
}
