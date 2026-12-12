import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:stage5/features/progress/domain/climbing_progress.dart';
import 'package:stage5/features/progress/domain/rpe_progress.dart';
import 'package:stage5/features/progress/presentation/climbing_progress_providers.dart';
import 'package:stage5/features/progress/presentation/rpe_progress_chart.dart';
import 'package:stage5/features/progress/presentation/rpe_progress_providers.dart';
import 'package:stage5/features/progress/presentation/rpe_progress_screen.dart';

import 'rpe_progress_test.dart' show effort;

Future<void> pumpRpe(
  WidgetTester tester,
  Future<RpeProgressReport> Function(ProgressRange) load,
) async {
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, __) => const RpeProgressScreen()),
      GoRoute(
        path: '/athlete/workouts/:id',
        builder: (_, state) =>
            Scaffold(body: Text('Workout ${state.pathParameters['id']}')),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        progressClockProvider.overrideWithValue(() => DateTime(2026, 11, 7)),
        rpeProgressProvider.overrideWith((ref, range) => load(range)),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets(
      'same-name workouts select independently, fractional chart and source navigation',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var loads = 0;
    await pumpRpe(tester, (range) async {
      loads++;
      return RpeProgressReport(range, [
        effort('a', 6, DateTime(2026, 11, 6, 12)),
        effort('b', 7, DateTime(2026, 11, 6, 12)),
        effort('missing', null, DateTime(2026, 11, 6, 13)),
        effort('old', 10, DateTime(2026, 10, 15)),
      ]);
    });
    await tester.pumpAndSettle();
    final scroll = find
        .descendant(
          of: find.byKey(const Key('rpe-progress-scroll')),
          matching: find.byType(Scrollable),
        )
        .first;
    Future<void> tap(Finder finder) async {
      await tester.scrollUntilVisible(finder, 250, scrollable: scroll);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.byKey(const Key('rpe-range-week')));
    await tap(find.byKey(const Key('rpe-interval-year')));
    final painterFinder = find.byKey(const Key('progress-rpe-lines'));
    RpeChartPainter painter() =>
        tester.widget<CustomPaint>(painterFinder).painter! as RpeChartPainter;
    await tester.scrollUntilVisible(painterFinder, 250, scrollable: scroll);
    await tester.pumpAndSettle();
    expect(painter().values, [6.5]);
    expect(find.text('1 workout has no recorded RPE.'), findsOneWidget);
    await tap(find.text('Choose workouts'));
    expect(find.byKey(const Key('rpe-include-old')), findsNothing);
    await tap(find.byKey(const Key('rpe-include-b')));
    await tester.scrollUntilVisible(painterFinder, 250, scrollable: scroll);
    await tester.pumpAndSettle();
    expect(painter().values, [6.0]);
    expect(loads, 2);
    await tap(find.text('Exclude all workouts'));
    expect(find.text('No workouts selected for this range.'), findsOneWidget);
    await tap(find.text('Include all workouts'));
    await tap(find.byKey(const Key('progress-rpe-0')));
    expect(find.byKey(const Key('rpe-source-sheet')), findsOneWidget);
    expect(find.text('Same title · RPE 6'), findsOneWidget);
    expect(find.text('Same title · RPE 7'), findsOneWidget);
    expect(find.text('Same title · RPE not recorded'), findsOneWidget);
    await tester.tap(find.text('Same title · RPE 7'));
    await tester.pumpAndSettle();
    expect(find.text('Workout b'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('loading, safe error, retry, and empty history', (tester) async {
    final pending = Completer<RpeProgressReport>();
    var calls = 0;
    await pumpRpe(tester, (range) {
      calls++;
      if (calls == 1) {
        return pending.future;
      }
      return Future.value(RpeProgressReport(range, []));
    });
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    pending.completeError(StateError('private repository details'));
    await tester.pumpAndSettle();
    expect(find.text('Unable to load RPE progress'), findsOneWidget);
    expect(find.textContaining('private repository details'), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('No completed workouts in this range.'), findsOneWidget);
    expect(
      find.text('No recorded workout RPE in this selection.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('custom range is inclusive and bounded', (tester) async {
    final requests = <ProgressRange>[];
    await pumpRpe(tester, (range) async {
      requests.add(range);
      return RpeProgressReport(range, []);
    });
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('rpe-custom-range')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Switch to input'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), '11/06/2026');
    await tester.enterText(find.byType(TextField).at(1), '11/07/2026');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(requests.last.days, 2);
    expect(find.text('Custom range selected'), findsOneWidget);
  });
}
