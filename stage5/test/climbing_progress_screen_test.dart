import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:stage5/core/enums.dart';
import 'package:stage5/features/progress/domain/climbing_progress.dart';
import 'package:stage5/features/progress/presentation/climbing_progress_providers.dart';
import 'package:stage5/features/progress/presentation/climbing_progress_screen.dart';
import 'package:stage5/features/progress/presentation/progress_line_chart.dart';
import 'package:stage5/features/progress/presentation/rpe_progress_chart.dart';
import 'package:stage5/features/progress/presentation/workout_type_pie_chart.dart';
import 'support/climbing_progress_fixtures.dart';

Future<void> _pump(
  WidgetTester tester, {
  Future<ClimbingProgressReport> Function(ProgressRange)? load,
  List<ClimbingSession>? sessions,
}) async {
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, __) => const ClimbingProgressScreen()),
      GoRoute(
        path: '/athlete/workouts/:id',
        builder: (_, state) => Scaffold(
          body: Text('Pinned workout ${state.pathParameters['id']}'),
        ),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        progressClockProvider
            .overrideWithValue(() => DateTime(2026, 11, 7, 14)),
        climbingProgressProvider.overrideWith(
          (ref, range) =>
              load?.call(range) ??
              Future.value(
                ClimbingProgressReport(
                  range: range,
                  sessions: sessions ?? [progressSession()],
                ),
              ),
        ),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _reveal(WidgetTester tester, Finder finder) async {
  final scrollable = find
      .descendant(
        of: find.byKey(const Key('climbing-progress-scroll')),
        matching: find.byType(Scrollable),
      )
      .first;
  if (finder.evaluate().isEmpty) {
    tester.state<ScrollableState>(scrollable).position.jumpTo(0);
    await tester.pumpAndSettle();
  }
  await tester.scrollUntilVisible(finder, 300, scrollable: scrollable);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
      'grade pie respects sends and scale while overall RPE is retained',
      (tester) async {
    await _pump(tester, sessions: [
      progressSession(),
      ClimbingSession.fromWorkout(
        progressInstance(id: 'missing-climbs', actuals: []),
        progressVersion(),
      )!,
    ]);
    final pie = find.byKey(const Key('progress-grade-pie'));
    Future<Map<String, int>> counts() async {
      await _reveal(tester, pie);
      return (tester.widget<CustomPaint>(pie).painter!
              as ProgressPiePainter<String>)
          .counts;
    }

    expect(await counts(), {'V2': 3, 'V4': 1, 'V8': 4});
    await _reveal(tester, find.byKey(const Key('progress-sent-only')));
    await tester.tap(find.byKey(const Key('progress-sent-only')));
    await tester.pumpAndSettle();
    expect(await counts(), {'V2': 3, 'V4': 1});
    await _reveal(tester, find.byKey(const Key('progress-system-yds')));
    await tester.tap(find.byKey(const Key('progress-system-yds')));
    await tester.pumpAndSettle();
    expect(await counts(), {'5.11a': 1});
    await _reveal(tester, find.byKey(const Key('progress-rpe-lines')));
    final chart =
        tester.widget<RpeProgressChart>(find.byType(RpeProgressChart));
    expect(chart.report.observations, hasLength(2));
    expect(chart.report.observations.map((item) => item.recordedRpe),
        everyElement(7));
    expect(tester.takeException(), isNull);
  });

  testWidgets('date changes reload only in-range workouts in the selector',
      (tester) async {
    final requests = <ProgressRange>[];
    await _pump(tester, load: (range) async {
      requests.add(range);
      return ClimbingProgressReport(range: range, sessions: [
        progressSession(id: 'recent', workoutType: WorkoutType.climbingPower),
        progressSession(
          id: 'month',
          date: DateTime(2026, 10, 15),
          workoutType: WorkoutType.climbingEndurance,
        ),
        progressSession(
          id: 'comparison',
          date: DateTime(2026, 10, 1),
          workoutType: WorkoutType.climbingConditioning,
        ),
      ]);
    });
    Future<void> showWorkout(WorkoutType type, String id) async {
      final group = find.byKey(Key('progress-group-type:${type.name}'));
      if (group.evaluate().isEmpty) {
        await _reveal(tester, find.text('Choose workouts'));
        await tester.tap(find.text('Choose workouts'));
        await tester.pumpAndSettle();
      }
      final row = find.byKey(Key('progress-include-$id'));
      if (row.evaluate().isEmpty) {
        await _reveal(tester, group);
        await tester.tap(find.text(type.label));
        await tester.pumpAndSettle();
      }
      await _reveal(tester, row);
      expect(row, findsOneWidget);
    }

    await showWorkout(WorkoutType.climbingPower, 'recent');
    await showWorkout(WorkoutType.climbingEndurance, 'month');
    expect(find.byKey(const Key('progress-include-comparison')), findsNothing);
    expect(
      find.byKey(const Key('progress-group-type:climbingConditioning')),
      findsNothing,
    );
    await _reveal(tester, find.byKey(const Key('progress-range-week')));
    await tester.tap(find.byKey(const Key('progress-range-week')));
    await tester.pumpAndSettle();
    await showWorkout(WorkoutType.climbingPower, 'recent');
    expect(find.byKey(const Key('progress-include-month')), findsNothing);
    expect(
      find.byKey(const Key('progress-group-type:climbingEndurance')),
      findsNothing,
    );
    await _reveal(tester, find.byKey(const Key('progress-range-year')));
    await tester.tap(find.byKey(const Key('progress-range-year')));
    await tester.pumpAndSettle();
    await showWorkout(WorkoutType.climbingConditioning, 'comparison');
    await showWorkout(WorkoutType.climbingEndurance, 'month');
    await showWorkout(WorkoutType.climbingPower, 'recent');
    await _reveal(tester, find.byKey(const Key('progress-custom-range')));
    await tester.tap(find.byKey(const Key('progress-custom-range')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Switch to input'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), '10/15/2026');
    await tester.enterText(find.byType(TextField).at(1), '10/15/2026');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await showWorkout(WorkoutType.climbingEndurance, 'month');
    expect(find.byKey(const Key('progress-include-recent')), findsNothing);
    expect(find.byKey(const Key('progress-include-comparison')), findsNothing);
    expect(find.textContaining('Selected range'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const Key('progress-workout-selector')),
        matching: find.textContaining('Preceding period'),
      ),
      findsNothing,
    );
    expect(requests.map((range) => range.days), [30, 7, 365, 1]);
  });

  testWidgets('type pie replaces source list and reflects workout selection',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _pump(tester, sessions: [
      progressSession(id: 'limit'),
      progressSession(id: 'power', workoutType: WorkoutType.climbingPower),
      progressSession(id: 'power-2', workoutType: WorkoutType.climbingPower),
      progressSession(id: 'previous', date: DateTime(2026, 10, 1)),
    ]);
    final pie = find.byKey(const Key('progress-workout-type-pie'));
    await _reveal(tester, pie);
    expect(find.text('Climbing - Limit: 33.3% (1)'), findsOneWidget);
    expect(find.text('Climbing - Power: 66.7% (2)'), findsOneWidget);
    expect(find.text('Source workouts'), findsNothing);
    expect(find.byKey(const Key('progress-workout-limit')), findsNothing);
    final painter =
        tester.widget<CustomPaint>(pie).painter! as WorkoutTypePiePainter;
    expect(painter.counts,
        {WorkoutType.climbingLimit: 1, WorkoutType.climbingPower: 2});
    expect(tester.takeException(), isNull);
    await _reveal(tester, find.text('Choose workouts'));
    await tester.tap(find.text('Choose workouts'));
    await tester.pumpAndSettle();
    await _reveal(tester, find.text('Climbing - Limit'));
    await tester.tap(find.text('Climbing - Limit'));
    await tester.pumpAndSettle();
    await _reveal(tester, find.byKey(const Key('progress-include-limit')));
    await tester.tap(find.byKey(const Key('progress-include-limit')));
    await tester.pumpAndSettle();
    await _reveal(tester, pie);
    expect(find.text('Climbing - Power: 100.0% (2)'), findsOneWidget);
    expect(find.textContaining('Limit:'), findsNothing);
    await _reveal(tester, find.byKey(const Key('progress-exclude-all')));
    await tester.tap(find.byKey(const Key('progress-exclude-all')));
    await tester.pumpAndSettle();
    await _reveal(tester, find.byKey(const Key('progress-workout-types')));
    expect(
        find.text('No completed climbing workouts selected.'), findsOneWidget);
    expect(pie, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('intervals regroup all charts locally and preserve comparisons',
      (tester) async {
    var requests = 0;
    await _pump(tester, load: (range) async {
      requests++;
      return ClimbingProgressReport(range: range, sessions: [
        progressSession(id: 'oct-start', date: DateTime(2026, 10, 10)),
        progressSession(id: 'oct-end', date: DateTime(2026, 10, 25)),
        progressSession(id: 'nov-start', date: DateTime(2026, 11, 2)),
        progressSession(id: 'nov-end', date: DateTime(2026, 11, 7)),
        progressSession(id: 'previous', date: DateTime(2026, 10, 5)),
      ]);
    });
    expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const Key('progress-interval-week')),
            )
            .selected,
        isTrue);
    for (final (interval, count) in [
      (ProgressInterval.day, 30),
      (ProgressInterval.month, 2),
      (ProgressInterval.year, 1),
      (ProgressInterval.week, 5),
    ]) {
      await _reveal(
          tester, find.byKey(Key('progress-interval-${interval.name}')));
      await tester.tap(find.byKey(Key('progress-interval-${interval.name}')));
      await tester.pumpAndSettle();
      expect(find.text('1 in preceding 30 days'), findsOneWidget);
      expect(
          find.text('4 of 4 workouts included in this range'), findsOneWidget);
      await _reveal(tester, find.byKey(const Key('progress-grade-chart')));
      for (final prefix in ['volume', 'sends', 'grade-volume']) {
        final chart = tester.widget<ProgressLineChart>(
          find.byWidgetPredicate((widget) =>
              widget is ProgressLineChart && widget.keyPrefix == prefix),
        );
        expect(chart.interval, interval);
        expect(chart.ranges, hasLength(count));
        expect(
            chart.series.every((line) => line.values.length == count), isTrue);
        if (prefix == 'volume') {
          expect(
              chart.series.single.values
                  .whereType<int>()
                  .fold<int>(0, (sum, value) => sum + value),
              36);
          if (interval == ProgressInterval.month) {
            expect(chart.series.single.values, [18, 18]);
          }
        }
      }
      expect(requests, 1);
    }
    await _reveal(tester, find.byKey(const Key('progress-interval-month')));
    await tester.tap(find.byKey(const Key('progress-interval-month')));
    await tester.pumpAndSettle();
    await _reveal(tester, find.byKey(const Key('progress-range-week')));
    await tester.tap(find.byKey(const Key('progress-range-week')));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const Key('progress-interval-month')),
            )
            .selected,
        isTrue);
    expect(requests, 2);
  });
  for (final (interval, bucket, expected) in [
    (ProgressInterval.day, 16, ['oct-end']),
    (ProgressInterval.month, 0, ['oct-start', 'oct-end']),
    (ProgressInterval.year, 0, ['oct-start', 'oct-end', 'nov']),
  ]) {
    testWidgets('${interval.name} drill-down uses the selected bucket',
        (tester) async {
      final sessions = [
        progressSession(id: 'oct-start', date: DateTime(2026, 10, 10)),
        progressSession(id: 'oct-end', date: DateTime(2026, 10, 25)),
        progressSession(id: 'nov', date: DateTime(2026, 11, 2)),
      ];
      await _pump(tester, sessions: sessions);
      await tester.tap(find.byKey(Key('progress-interval-${interval.name}')));
      await tester.pumpAndSettle();
      final target = find.byKey(Key('progress-volume-$bucket'));
      await _reveal(tester, target);
      final chart = tester.widget<ProgressLineChart>(
        find.byWidgetPredicate((widget) =>
            widget is ProgressLineChart && widget.keyPrefix == 'volume'),
      );
      expect(
        sessions
            .where((session) => chart.ranges[bucket].contains(session.date))
            .map((session) => session.instanceId),
        expected,
      );
      await tester.tap(target);
      await tester.pumpAndSettle();
      final sheet = find.byKey(const Key('progress-source-sheet'));
      for (final id in ['oct-start', 'oct-end', 'nov'].reversed) {
        final workout = find.descendant(
          of: sheet,
          matching: find.byKey(Key('progress-workout-$id')),
        );
        if (expected.contains(id)) {
          await tester.scrollUntilVisible(workout, 200,
              scrollable: find
                  .descendant(
                    of: sheet,
                    matching: find.byType(Scrollable),
                  )
                  .first);
          await tester.pumpAndSettle();
        }
        expect(workout, expected.contains(id) ? findsOneWidget : findsNothing);
      }
    });
  }
  testWidgets(
      'checkboxes update current charts without changing comparisons or refetching',
      (tester) async {
    var requests = 0;
    await _pump(
      tester,
      load: (range) async {
        requests++;
        return ClimbingProgressReport(
          range: range,
          sessions: [
            progressSession(id: 'first'),
            progressSession(
              id: 'second',
              grade: 'V6',
              date: DateTime(2026, 11, 5),
            ),
            progressSession(id: 'previous', date: DateTime(2026, 10, 5)),
          ],
        );
      },
    );
    await tester.tap(find.text('Choose workouts'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Climbing - Limit'));
    await tester.pumpAndSettle();
    await _reveal(tester, find.byKey(const Key('progress-include-second')));
    await tester.tap(find.byKey(const Key('progress-include-second')));
    await tester.pumpAndSettle();
    expect(find.text('1 of 2 workouts included in this range'), findsOneWidget);
    await _reveal(tester, find.byKey(const Key('progress-highest-send')));
    expect(find.text('V8 - preceding period: V8'), findsOneWidget);
    expect(find.byKey(const Key('progress-workout-second')), findsNothing);
    expect(find.byKey(const Key('progress-include-previous')), findsNothing);
    expect(find.textContaining('Selected range'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const Key('progress-workout-selector')),
        matching: find.textContaining('Preceding period'),
      ),
      findsNothing,
    );
    await _reveal(tester, find.byKey(const Key('progress-exclude-all')));
    await tester.tap(find.byKey(const Key('progress-exclude-all')));
    await tester.pumpAndSettle();
    expect(find.text('No workouts selected for this range.'), findsOneWidget);
    expect(find.text('1 in preceding 30 days'), findsOneWidget);
    await _reveal(tester, find.byKey(const Key('progress-include-all')));
    await tester.tap(find.byKey(const Key('progress-include-all')));
    await tester.pumpAndSettle();
    expect(find.text('2 of 2 workouts included in this range'), findsOneWidget);
    expect(requests, 1);
  });
  testWidgets(
      'type groups show current-range program context and leave comparisons unchanged',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var requests = 0;
    await _pump(
      tester,
      load: (range) async {
        requests++;
        return ClimbingProgressReport(
          range: range,
          sessions: [
            progressSession(
              id: 'first',
              programId: 'first',
              programName: 'Climbing plan',
            ),
            progressSession(
              id: 'second',
              programId: 'first',
              programName: 'Climbing plan',
            ),
            progressSession(
              id: 'comparison',
              programId: 'first',
              programName: 'Climbing plan',
              date: DateTime(2026, 10, 5),
            ),
            progressSession(
              id: 'other',
              programId: 'other',
              programName: 'Other plan',
              workoutType: WorkoutType.climbingPower,
            ),
            progressSession(
              id: 'independent',
              workoutType: WorkoutType.climbingEndurance,
            ),
          ],
        );
      },
    );
    await tester.tap(find.text('Choose workouts'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('progress-include-first')), findsNothing);
    await _reveal(tester, find.text('Climbing - Limit'));
    await tester.tap(find.text('Climbing - Limit'));
    await tester.pumpAndSettle();
    await _reveal(tester, find.byKey(const Key('progress-include-second')));
    await tester.tap(find.byKey(const Key('progress-include-second')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Climbing plan ·'), findsWidgets);
    final check =
        find.byKey(const Key('progress-group-check-type:climbingLimit'));
    expect(tester.widget<Checkbox>(check).value, isNull);
    await _reveal(tester, check);
    await tester.tap(check);
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(check).value, isTrue);
    await tester.tap(check);
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(check).value, isFalse);
    expect(find.text('2 of 4 workouts included in this range'), findsOneWidget);
    expect(find.text('1 in preceding 30 days'), findsOneWidget);
    expect(find.byKey(const Key('progress-include-comparison')), findsNothing);
    await _reveal(tester, find.text('Climbing - Limit'));
    await tester.tap(find.text('Climbing - Limit'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('progress-include-first')), findsNothing);
    await _reveal(tester, check);
    await tester.tap(check);
    await tester.pumpAndSettle();
    expect(find.text('4 of 4 workouts included in this range'), findsOneWidget);
    await _reveal(tester, find.text('Climbing - Power'));
    await tester.tap(find.text('Climbing - Power'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Other plan ·'), findsOneWidget);
    await _reveal(tester, find.text('Climbing - Endurance'));
    await tester.tap(find.text('Climbing - Endurance'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Independent workout ·'), findsOneWidget);
    expect(requests, 1);
    expect(tester.takeException(), isNull);
  });
  testWidgets('defaults to 30 days and supports 7, 14, and 12 month presets',
      (tester) async {
    final requests = <ProgressRange>[];
    await _pump(
      tester,
      load: (range) async {
        requests.add(range);
        return ClimbingProgressReport(
          range: range,
          sessions: [progressSession()],
        );
      },
    );
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const Key('progress-range-month')))
          .selected,
      isTrue,
    );
    expect(requests.last.days, 30);
    for (final pair in [('week', 7), ('fortnight', 14), ('year', 365)]) {
      await tester.tap(find.byKey(Key('progress-range-${pair.$1}')));
      await tester.pumpAndSettle();
      expect(requests.last.days, pair.$2);
    }
    await tester.tap(find.byTooltip('Refresh progress'));
    await tester.pumpAndSettle();
    expect(requests.length, 5);
  });
  testWidgets(
      'switching scales changes counts and send trends without mixing grades',
      (tester) async {
    await _pump(tester);
    await _reveal(tester, find.byKey(const Key('progress-grade-vScale-V8')));
    expect(find.byKey(const Key('progress-grade-vScale-V2')), findsOneWidget);
    await _reveal(tester, find.byKey(const Key('progress-highest-send')));
    expect(
      find.text('V8 - preceding period: No recorded climbs'),
      findsOneWidget,
    );
    await _reveal(tester, find.byKey(const Key('progress-system-yds')));
    await tester.tap(find.byKey(const Key('progress-system-yds')));
    await tester.pumpAndSettle();
    await _reveal(tester, find.byKey(const Key('progress-grade-yds-5.11a')));
    expect(find.byKey(const Key('progress-grade-vScale-V8')), findsNothing);
    await _reveal(tester, find.byKey(const Key('progress-highest-send')));
    expect(
      find.text('5.11a - preceding period: No recorded climbs'),
      findsOneWidget,
    );
  });
  testWidgets(
      'chart point opens source workouts and navigates to immutable detail',
      (tester) async {
    await _pump(tester);
    await _reveal(tester, find.byKey(const Key('progress-volume-4')));
    await tester.tap(find.byKey(const Key('progress-volume-4')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('progress-source-sheet')), findsOneWidget);
    expect(find.textContaining('2 recorded attempts'), findsWidgets);
    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('progress-source-sheet')),
        matching: find.byKey(const Key('progress-workout-workout')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Pinned workout workout'), findsOneWidget);
  });
  testWidgets('phone layout has no overflow and shows circuit sources',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _pump(tester);
    await _reveal(tester, find.textContaining('Climbing Circuit'));
    expect(find.textContaining('1/2 rows'), findsOneWidget);
    expect(
      find.textContaining('V2 x 3, max 2 attempts per climb'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('empty and unrecorded states are explicit', (tester) async {
    await _pump(tester, sessions: []);
    expect(
      find.text('No completed climbing workouts in this range.'),
      findsOneWidget,
    );
    expect(find.text('Not recorded'), findsWidgets);
  });
  testWidgets(
      'weekly line charts show overall volume, grade breakdown and no essays',
      (tester) async {
    await _pump(tester);
    ProgressLineChartPainter painter(String prefix) => tester
        .widget<CustomPaint>(find.byKey(Key('progress-$prefix-lines')))
        .painter! as ProgressLineChartPainter;
    expect(painter('volume').series.single.values, [0, 0, 0, 0, 9]);
    expect(
      painter('volume')
          .segmentsFor(
            painter('volume').series.single,
            const Size(320, 240),
          )
          .single,
      hasLength(5),
    );
    expect(painter('sends').series.single.values, [null, null, null, null, 10]);
    expect(
      painter('grade-volume').series.map((line) => line.label).toList(),
      ['V2', 'V4', 'V8'],
    );
    expect(painter('grade-volume').series.last.values, [0, 0, 0, 0, 4]);
    expect(find.textContaining('Dates use actual'), findsNothing);
    expect(find.textContaining('Counts combine'), findsNothing);
    expect(find.textContaining('Grades are ordered'), findsNothing);
    expect(find.textContaining('Attempts are the recorded'), findsNothing);
    expect(find.textContaining('Each immutable workout'), findsNothing);
    expect(find.textContaining('Selections stay in this view'), findsNothing);
    expect(find.text('How progress is measured'), findsNothing);
    await _reveal(tester, find.byKey(const Key('progress-grade-vScale-V8')));
    await tester.tap(find.byKey(const Key('progress-grade-vScale-V8')));
    await tester.pumpAndSettle();
    expect(
      painter('grade-volume').series.map((line) => line.label),
      ['V2', 'V4'],
    );
    expect(painter('volume').series.single.values.last, 9);
  });
  testWidgets('load failure offers working Retry', (tester) async {
    var requests = 0;
    await _pump(
      tester,
      load: (range) {
        requests++;
        if (requests == 1) return Future.error(StateError('Denied'));
        return Future.value(
          ClimbingProgressReport(range: range, sessions: [progressSession()]),
        );
      },
    );
    expect(find.text('Unable to load climbing progress'), findsOneWidget);
    expect(find.textContaining('Denied'), findsNothing);
    expect(find.text('Check your connection and try again.'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Unable to load climbing progress'), findsNothing);
    expect(requests, 2);
  });

  testWidgets(
      'sent-only checkbox filters all charts and restores all climbs without a fetch',
      (tester) async {
    var requests = 0;
    await _pump(tester, load: (range) {
      requests++;
      return Future.value(ClimbingProgressReport(range: range, sessions: [
        progressSession(),
        progressSession(id: 'previous', date: DateTime(2026, 10, 1))
      ]));
    });
    final toggle = find.byKey(const Key('progress-sent-only'));
    await _reveal(tester, toggle);
    expect(tester.widget<CheckboxListTile>(toggle).value, isFalse);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    ProgressLineChartPainter painter(String prefix) => tester
        .widget<CustomPaint>(find.byKey(Key('progress-$prefix-lines')))
        .painter! as ProgressLineChartPainter;
    expect(painter('volume').series.single.values.last, 5);
    expect(painter('sends').series.single.values.last, 6);
    expect(
        painter('grade-volume').series.map((line) => line.label), ['V2', 'V4']);
    await _reveal(tester, find.byKey(const Key('progress-highest-send')));
    expect(find.text('V4 - preceding period: V4'), findsOneWidget);
    await _reveal(tester, toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(painter('volume').series.single.values.last, 9);
    expect(painter('sends').series.single.values.last, 10);
    expect(painter('grade-volume').series.map((line) => line.label),
        ['V2', 'V4', 'V8']);
    expect(requests, 1);
  });
  testWidgets(
      'custom date input applies inclusive range and rejects oversize ranges',
      (tester) async {
    final requests = <ProgressRange>[];
    await _pump(
      tester,
      load: (range) async {
        requests.add(range);
        return ClimbingProgressReport(range: range, sessions: []);
      },
    );
    Future<void> pick(String start, String end) async {
      await tester.tap(find.byKey(const Key('progress-custom-range')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Switch to input'));
      await tester.pumpAndSettle();
      final inputs = find.byType(TextField);
      await tester.enterText(inputs.at(0), start);
      await tester.enterText(inputs.at(1), end);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
    }

    await pick('10/25/2026', '11/7/2026');
    expect(requests.last.days, 14);
    expect(find.text('2026-10-25 to 2026-11-07'), findsOneWidget);
    expect(find.text('Custom range selected'), findsOneWidget);
    await pick('1/1/2024', '11/7/2026');
    expect(find.text('Select a date range of 1 to 366 days.'), findsOneWidget);
    expect(requests.length, 2);
  });
}
