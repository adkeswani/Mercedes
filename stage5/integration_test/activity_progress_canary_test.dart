import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:stage5/app.dart';
import 'package:stage5/core/browser_smoke_config.dart';
import 'package:stage5/features/progress/presentation/progress_line_chart.dart';
import 'package:stage5/features/workouts/presentation/workout_completion_screen.dart';
import 'package:stage5/main.dart' as app;
import 'support/browser_test_wait.dart';
import 'support/router_test_utils.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('numeric completion and visible exercise progress charts',
      (tester) async {
    final role = browserSmokeConfig.identityRole!;
    final waits = BrowserTestWaitContext(
      identity: role.name,
      testFile: 'integration_test/activity_progress_canary_test.dart',
      artifactPath: const String.fromEnvironment('BROWSER_TEST_ARTIFACT_PATH'),
      currentRoute: () => mountedAppRouter(tester)
          .routeInformationProvider
          .value
          .uri
          .toString(),
    );
    final progressList = find.byKey(const Key('activity-progress-scroll'));
    Finder chart(String metric) => find.byKey(Key('activity-chart-$metric'));
    Finder chartCard(String metric) =>
        find.ancestor(of: chart(metric), matching: find.byType(Card)).first;
    Future<void> showChart(String metric) async {
      await Scrollable.ensureVisible(
        tester.element(chartCard(metric)),
        alignment: .5,
      );
      await tester.pumpAndSettle();
    }

    void expectVisibleChart(String metric) {
      final viewport = tester.getRect(progressList);
      final card = tester.getRect(chartCard(metric));
      expect(card.top, greaterThanOrEqualTo(viewport.top - 1));
      expect(card.bottom, lessThanOrEqualTo(viewport.bottom + 1));
      expect(chart(metric).hitTestable(), findsOneWidget);
      final plot = find.byKey(Key('progress-exercise-$metric-lines'));
      expect(plot, findsOneWidget);
      expect(tester.getSize(plot).height, 240);
      expect(tester.getSize(plot).width, greaterThan(200));
    }

    Future<void> wait(String condition, Finder finder) =>
        waits.waitForCondition(
          condition: condition,
          isSatisfied: () => finder.evaluate().isNotEmpty,
          pump: () => tester.pump(const Duration(milliseconds: 100)),
        );
    await waits.runStep('initialize app', app.initializeMercedesApp,
        timeout: const Duration(seconds: 30));
    await tester.pumpWidget(const ProviderScope(child: MercedesApp()));
    await wait('login control', find.byKey(browserSmokeLoginButtonKey));
    await tester.tap(find.byKey(browserSmokeLoginButtonKey));
    await wait('authenticated app', find.byKey(authenticatedAppEntryKey));
    if (role == BrowserSmokeIdentityRole.athlete) {
      mountedAppRouter(tester)
          .go('/athlete/workouts/browser-exercise-types-workout');
      await wait('numeric completion fields',
          find.widgetWithText(TextField, 'Weight (lb)'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Reps'), '8');
      await tester.enterText(
          find.widgetWithText(TextField, 'Weight (lb)'), '50');
      FocusManager.instance.primaryFocus?.unfocus();
      final complete = find.text('Mark as Completed');
      await waits.runStep('complete numeric activity', () async {
        await tester.scrollUntilVisible(complete, 250,
            scrollable: find
                .descendant(
                  of: find.byKey(WorkoutCompletionScreen.listKey),
                  matching: find.byType(Scrollable),
                )
                .first);
        await tester.ensureVisible(complete);
        await tester.pumpAndSettle();
        await tester.tap(complete);
      });
      await wait(
          'completed confirmation', find.textContaining('Workout completed'));
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    }
    mountedAppRouter(tester).go('/athlete/progress');
    await wait('activity hub link',
        find.byKey(const Key('progress-category-activity')));
    await tester.tap(find.byKey(const Key('progress-category-activity')));
    await wait('exercise progress title', find.text('Exercise progress'));
    if (role == BrowserSmokeIdentityRole.trainer) {
      await wait('trainer own empty exercise history',
          find.text('No completed exercises in this date range.'));
      await tester.pumpAndSettle();
      await waits.captureAfterAssertions('empty exercise progress screenshot',
          () => binding.takeScreenshot('trainer-exercise-progress-empty'));
      return;
    }
    await wait('exercise selection', find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    final source =
        find.widgetWithText(CheckboxListTile, 'Browser Trainer Exercise');
    expect(
        find.descendant(
          of: source,
          matching: find.textContaining('3 recordings'),
        ),
        findsOneWidget);
    expect(chart('weight'), findsNothing);
    await tester.ensureVisible(source);
    await tester.pumpAndSettle();
    await tester.tap(source);
    await tester.pumpAndSettle();
    for (final metric in ['reps', 'weight']) {
      await waits.runStep('verify visible $metric chart', () async {
        await showChart(metric);
        expectVisibleChart(metric);
      });
    }
    expect(find.textContaining('0 to '), findsNothing);
    for (final entry in {'reps': '10', 'weight': '50'}.entries) {
      expect(
          find.descendant(
            of: chart(entry.key),
            matching: find.text(entry.value),
          ),
          findsOneWidget);
    }
    final weightPlot = find.byKey(const Key('progress-exercise-weight-lines'));
    final painter = tester.widget<CustomPaint>(weightPlot).painter!
        as ProgressLineChartPainter;
    expect(painter.series.single.values, [40, 45, 50]);
    final oldestPoint =
        painter.markerPositions(tester.getSize(weightPlot))['weight']!.first!;
    await tester.tapAt(tester.getTopLeft(weightPlot) + oldestPoint);
    await waits.waitForCondition(
      condition: 'oldest chart point opens its pinned completion',
      isSatisfied: () =>
          mountedAppRouter(tester).routeInformationProvider.value.uri.path ==
          '/athlete/workouts/browser-exercise-progress-7',
      pump: () => tester.pump(const Duration(milliseconds: 100)),
    );
    await wait('pinned completed workout',
        find.text('Browser Exercise Types Workout'));
    mountedAppRouter(tester).pop();
    await tester.pumpAndSettle();
    expect(chart('weight'), findsOneWidget);
    await waits.captureAfterAssertions(
        'exercise selector and chart screenshots', () async {
      await tester.ensureVisible(source);
      await tester.pumpAndSettle();
      await binding.takeScreenshot('athlete-exercise-progress-selection');
      for (final metric in ['reps', 'weight']) {
        await showChart(metric);
        await binding.takeScreenshot('athlete-exercise-progress-$metric');
      }
    });
  });
}
