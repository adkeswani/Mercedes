import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:stage5/core/enums.dart';
import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/progress/domain/activity_progress.dart';
import 'package:stage5/features/progress/presentation/activity_progress_screen.dart';
import 'package:stage5/features/progress/presentation/climbing_progress_providers.dart';
import 'package:stage5/features/workouts/domain/workout_instance.dart';
import 'package:stage5/features/workouts/domain/workout_template.dart';
import 'support/climbing_progress_fixtures.dart';

void main() {
  final slot = ExerciseSlot(
      exerciseId: 'instructions',
      slotId: 'bench',
      exerciseName: 'Bench press',
      sortOrder: 0,
      mode: ExerciseMode.reps);
  final version = WorkoutTemplateVersion(
      versionNumber: 1,
      publishedAt: DateTime(2026),
      blocks: [
        StandardExerciseBlock(blockId: 'b', sortOrder: 0, exercise: slot)
      ]);
  List<ActivityObservation> observations() => [
        for (final id in ['first', 'second'])
          ...ActivityObservation.fromWorkout(
              progressInstance(id: id, actuals: [
                ExerciseActual(
                    exerciseId: 'instructions',
                    slotId: 'bench',
                    mode: ExerciseMode.reps,
                    sets: 3,
                    reps: 8,
                    weight: 0),
              ]),
              version,
              workoutName: 'Strength workout'),
      ];

  Future<void> pump(WidgetTester tester, {bool fail = false}) async {
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const ActivityProgressScreen()),
      GoRoute(
          path: '/athlete/workouts/:id',
          builder: (_, state) =>
              Scaffold(body: Text('Pinned ${state.pathParameters['id']}'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(overrides: [
      authStateProvider.overrideWith((ref) => const Stream.empty()),
      progressClockProvider.overrideWithValue(() => DateTime(2026, 11, 7)),
      activityProgressProvider.overrideWith((ref, range) async {
        if (fail) throw StateError('Unavailable');
        return ActivityProgressReport(range, observations());
      }),
    ], child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'source activity selects repeated completions and opens pinned history',
      (tester) async {
    await pump(tester);
    expect(find.text('Exercise progress'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsOneWidget);
    expect(find.textContaining('2 recordings'), findsOneWidget);
    expect(find.byKey(const Key('activity-chart-weight')), findsNothing);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    final chart = find.byKey(const Key('activity-chart-weight'));
    await tester.scrollUntilVisible(chart, 250,
        scrollable: find.byType(Scrollable).first);
    expect(chart, findsOneWidget);
    await tester.ensureVisible(chart);
    await tester.pumpAndSettle();
    await tester.tap(chart);
    await tester.pumpAndSettle();
    expect(find.textContaining('Pinned '), findsOneWidget);
  });

  testWidgets(
      'search filters source choices and clearing does not save a group',
      (tester) async {
    await pump(tester);
    await tester.enterText(
        find.byKey(const Key('activity-progress-search')), 'missing');
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(find.text('No matching exercises.'), findsOneWidget);
    await tester.enterText(
        find.byKey(const Key('activity-progress-search')), 'Bench');
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear selection'));
    await tester.pumpAndSettle();
    expect(
        (tester.widget(find.byType(CheckboxListTile)) as CheckboxListTile)
            .value,
        false);
    expect(find.byKey(const Key('activity-chart-reps')), findsNothing);
  });

  testWidgets('load errors are explicit with Retry', (tester) async {
    await pump(tester, fail: true);
    expect(find.text('Unable to load exercise progress'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });
}
