import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:stage5/core/enums.dart';
import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/progress/domain/activity_progress.dart';
import 'package:stage5/features/progress/presentation/activity_progress_screen.dart';
import 'package:stage5/features/progress/presentation/climbing_progress_providers.dart';
import 'package:stage5/features/progress/presentation/progress_line_chart.dart';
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
  List<ActivityObservation> observations({int reps = 8, int weight = 0}) => [
        for (final id in ['first', 'second'])
          ...ActivityObservation.fromWorkout(
              progressInstance(id: id, actuals: [
                ExerciseActual(
                    exerciseId: 'instructions',
                    slotId: 'bench',
                    mode: ExerciseMode.reps,
                    sets: 3,
                    reps: reps,
                    weight: weight),
              ]),
              version,
              workoutName: 'Strength workout'),
      ];

  Future<void> pump(WidgetTester tester,
      {bool fail = false,
      int reps = 8,
      int weight = 0,
      List<ActivityObservation>? source}) async {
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
        return ActivityProgressReport(
            range, source ?? observations(reps: reps, weight: weight));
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
    expect(find.textContaining('version'), findsNothing);
    expect(find.textContaining('block 1'), findsNothing);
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

  testWidgets(
      'numeric axes scale independently beyond the example rep and load values',
      (tester) async {
    await pump(tester, reps: 32, weight: 7500);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    expect(find.textContaining('0 to '), findsNothing);
    for (final entry in {'reps': 32, 'weight': 7500}.entries) {
      final chart = find.byKey(Key('activity-chart-${entry.key}'));
      expect(find.descendant(of: chart, matching: find.text('${entry.value}')),
          findsOneWidget);
      final paint = find.byKey(Key('progress-exercise-${entry.key}-lines'));
      final painter = tester.widget<CustomPaint>(paint).painter!
          as ProgressLineChartPainter;
      expect(painter.maximum, entry.value);
      expect(painter.series.single.values, [entry.value, entry.value]);
    }
  });

  testWidgets('load errors are explicit with Retry', (tester) async {
    await pump(tester, fail: true);
    expect(find.text('Unable to load exercise progress'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.textContaining('Unavailable'), findsNothing);
    expect(find.text('Check your connection and try again.'), findsOneWidget);
  });

  testWidgets('all-zero reps remain visible chart points and open history',
      (tester) async {
    final source = ActivityObservation.fromWorkout(
        progressInstance(id: 'zero-attempt', actuals: [
          ExerciseActual(
              exerciseId: 'instructions',
              slotId: 'bench',
              mode: ExerciseMode.reps,
              setResults: const [
                ExerciseSetActual(reps: 0, weight: 50),
                ExerciseSetActual(reps: 0, weight: 0),
              ]),
        ]),
        version,
        workoutName: 'Strength workout');
    await pump(tester, source: source);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    final paint = find.byKey(const Key('progress-exercise-reps-lines'));
    final painter =
        tester.widget<CustomPaint>(paint).painter! as ProgressLineChartPainter;
    expect(painter.series.single.values, [0, 0]);
    expect(painter.maximum, 1);
    final size = tester.getSize(paint);
    expect(painter.markerPositions(size)['reps']!.map((point) => point!.dy),
        everyElement(ProgressLineChartPainter.plotRect(size).bottom));
    expect(find.text('No recorded data in this range.'), findsNothing);
    expect(find.textContaining('Set 1: 0 reps / 50 lb'), findsOneWidget);
    final point = find.byKey(const Key('progress-exercise-reps-0'));
    await tester.ensureVisible(point);
    await tester.pumpAndSettle();
    await tester.tap(point);
    await tester.pumpAndSettle();
    expect(find.text('Pinned zero-attempt'), findsOneWidget);
  });

  testWidgets(
      'same-named activities remain distinguishable without internal versions',
      (tester) async {
    final second = WorkoutTemplateVersion(
        versionNumber: 2, publishedAt: DateTime(2026), blocks: version.blocks);
    final source = [
      ...observations(),
      ...ActivityObservation.fromWorkout(
          progressInstance(id: 'updated', version: 2), second,
          workoutName: 'Strength workout'),
    ];
    await pump(tester, source: source);
    expect(find.byType(CheckboxListTile), findsNWidgets(2));
    final labels = tester
        .widgetList<CheckboxListTile>(find.byType(CheckboxListTile))
        .map((widget) => (widget.subtitle! as Text).data!)
        .toList();
    expect(labels.toSet(), hasLength(2));
    expect(labels.first, contains('Bench press (1)'));
    expect(labels.last, contains('Bench press (2)'));
    for (final label in labels) {
      expect(label, isNot(contains('version')));
      expect(label, isNot(contains('slot')));
      expect(label, isNot(contains('block')));
    }
    await tester.tap(find.byType(CheckboxListTile).last);
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<CheckboxListTile>(find.byType(CheckboxListTile).first)
            .value,
        false);
    expect(
        tester
            .widget<CheckboxListTile>(find.byType(CheckboxListTile).last)
            .value,
        true);
  });

  testWidgets('separate set markers preserve their values and history labels',
      (tester) async {
    final source = ActivityObservation.fromWorkout(
        progressInstance(actuals: [
          ExerciseActual(
              exerciseId: 'instructions',
              slotId: 'bench',
              mode: ExerciseMode.reps,
              setResults: const [
                ExerciseSetActual(reps: 8, weight: 50),
                ExerciseSetActual(reps: 6, weight: 55),
              ]),
        ]),
        version,
        workoutName: 'Strength workout');
    await pump(tester, source: source);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    final paint = find.byKey(const Key('progress-exercise-weight-lines'));
    final painter =
        tester.widget<CustomPaint>(paint).painter! as ProgressLineChartPainter;
    expect(painter.series.single.values, [50, 55]);
    expect(painter.markerPositions(tester.getSize(paint))['weight']!.toSet(),
        hasLength(2));
    expect(find.textContaining('Set 1: 8 reps / 50 lb'), findsOneWidget);
    expect(find.textContaining('Set 2: 6 reps / 55 lb'), findsOneWidget);
  });
}
