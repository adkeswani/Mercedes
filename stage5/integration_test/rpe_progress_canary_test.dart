import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:stage5/app.dart';
import 'package:stage5/core/browser_smoke_config.dart';
import 'package:stage5/features/progress/presentation/rpe_progress_chart.dart';
import 'package:stage5/features/workouts/presentation/workout_completion_screen.dart';
import 'package:stage5/main.dart' as app;

import 'support/browser_test_wait.dart';
import 'support/router_test_utils.dart';

const _testFile = 'integration_test/rpe_progress_canary_test.dart';
const _artifactPath = String.fromEnvironment(
  'BROWSER_TEST_ARTIFACT_PATH',
  defaultValue: '<not provided>',
);

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('RPE Progress selection, averages, dates, and workout history',
      (tester) async {
    final role = browserSmokeConfig.identityRole!;
    final waits = BrowserTestWaitContext(
      identity: role.name,
      testFile: _testFile,
      artifactPath: _artifactPath,
      currentRoute: () => mountedAppRouter(tester)
          .routeInformationProvider
          .value
          .uri
          .toString(),
    );
    Future<void> wait(String condition, bool Function() satisfied) =>
        waits.waitForCondition(
          condition: condition,
          isSatisfied: satisfied,
          pump: () => tester.pump(const Duration(milliseconds: 100)),
        );
    Future<void> reveal(Finder finder, String condition) async {
      final scrollable = find
          .descendant(
            of: find.byKey(const Key('rpe-progress-scroll')),
            matching: find.byType(Scrollable),
          )
          .first;
      if (finder.evaluate().isEmpty) {
        tester.state<ScrollableState>(scrollable).position.jumpTo(0);
        await tester.pumpAndSettle();
      }
      await waits.runStep(
        condition,
        () => tester.scrollUntilVisible(finder, 250, scrollable: scrollable),
      );
      await tester.pumpAndSettle();
    }

    Future<void> tap(Finder finder, String condition) async {
      await reveal(finder, condition);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    RpeProgressChart chart() =>
        tester.widget<RpeProgressChart>(find.byType(RpeProgressChart));
    bool hasRange(int days) =>
        find.byType(RpeProgressChart).evaluate().isNotEmpty &&
        chart().report.range.days == days;

    await waits.runStep(
      'initialize emulators',
      app.initializeMercedesApp,
      timeout: const Duration(seconds: 30),
    );
    await tester.pumpWidget(const ProviderScope(child: MercedesApp()));
    await wait(
      'login control',
      () => find.byKey(browserSmokeLoginButtonKey).evaluate().isNotEmpty,
    );
    await tester.tap(find.byKey(browserSmokeLoginButtonKey));
    await wait(
      'authenticated application',
      () => find.byKey(authenticatedAppEntryKey).evaluate().isNotEmpty,
    );
    mountedAppRouter(tester).go('/athlete/progress');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('progress-category-rpe')));
    await wait(
      'RPE Progress loaded',
      () => find.byType(RpeProgressChart).evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();
    expect(
      mountedAppRouter(tester).routeInformationProvider.value.uri.path,
      '/athlete/progress/rpe',
    );

    if (role == BrowserSmokeIdentityRole.trainer) {
      expect(find.text('No completed workouts in this range.'), findsOneWidget);
      expect(chart().report.observations, isEmpty);
      await tap(
          find.byKey(const Key('rpe-range-year')), 'trainer yearly range');
      await wait(
        'trainer yearly report',
        () =>
            find.byType(RpeProgressChart).evaluate().isNotEmpty &&
            chart().report.range.days > 300,
      );
      expect(chart().report.observations, isEmpty);
      expect(find.byKey(const Key('rpe-workout-selector')), findsNothing);
      await waits.captureAfterAssertions(
        'trainer own RPE screenshot',
        () async => binding.takeScreenshot('trainer-own-rpe-empty'),
      );
      return;
    }

    await tap(find.text('Choose workouts'), 'open workout selection');
    await tap(find.text('Exclude all workouts'), 'exclude all workouts');
    expect(find.text('No workouts selected for this range.'), findsOneWidget);
    expect(
      find.text('No recorded workout RPE in this selection.'),
      findsOneWidget,
    );
    for (final age in [1, 2, 3]) {
      await tap(
        find.byKey(Key('rpe-include-browser-progress-$age')),
        'include workout from $age days ago',
      );
    }
    await tap(find.text('Choose workouts'), 'collapse workout selection');
    await tap(
      find.byKey(const Key('rpe-interval-year')),
      'yearly RPE intervals',
    );
    await reveal(find.byKey(const Key('progress-rpe-lines')), 'RPE timeline');
    expect(
      chart().report.observations.map((item) => item.instanceId).toSet(),
      {'browser-progress-1', 'browser-progress-2', 'browser-progress-3'},
    );
    final now = DateTime.now();
    final fixtureDays = [
      for (final age in [1, 2, 3]) DateTime(now.year, now.month, now.day - age),
    ];
    final firstYear = chart().report.range.start.year;
    final expectedValues = [
      for (var year = firstYear; year <= now.year; year++)
        if (fixtureDays[0].year == year && fixtureDays[1].year == year)
          7.5
        else if (fixtureDays[0].year == year)
          6.0
        else if (fixtureDays[1].year == year)
          9.0
        else
          null,
    ];
    expect(
      tester
          .widget<CustomPaint>(find.byKey(const Key('progress-rpe-lines')))
          .painter,
      isA<RpeChartPainter>().having(
        (painter) => painter.values,
        'calendar-year averages',
        expectedValues,
      ),
    );
    expect(find.text('1 workout has no recorded RPE.'), findsOneWidget);
    final sheet = find.byKey(const Key('rpe-source-sheet'));
    for (var index = 0; index < expectedValues.length; index++) {
      await tap(
        find.byKey(Key('progress-rpe-$index')),
        'open calendar-year interval $index',
      );
      expect(sheet, findsOneWidget);
      for (var source = 0; source < fixtureDays.length; source++) {
        expect(
          find.descendant(
            of: sheet,
            matching: find.textContaining(
              'RPE ${['6', '9', 'not recorded'][source]}',
            ),
          ),
          fixtureDays[source].year == firstYear + index
              ? findsOneWidget
              : findsNothing,
        );
      }
      await tester.tap(find.byTooltip('Close workout details'));
      await tester.pumpAndSettle();
    }
    await tap(
      find.byKey(Key('progress-rpe-${fixtureDays[0].year - firstYear}')),
      'reopen recorded workout details',
    );
    await tester.tap(
      find.descendant(of: sheet, matching: find.textContaining('RPE 6')),
    );
    await wait(
      'immutable workout history',
      () => find.byKey(WorkoutCompletionScreen.titleKey).evaluate().isNotEmpty,
    );
    expect(
      tester
          .widget<WorkoutCompletionScreen>(find.byType(WorkoutCompletionScreen))
          .instanceId,
      'browser-progress-1',
    );
    mountedAppRouter(tester).go('/athlete/progress/rpe');
    await wait(
      'return to RPE Progress',
      () => find.byType(RpeProgressChart).evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();
    await tap(find.text('Choose workouts'), 'reopen workout selection');
    await tap(
        find.text('Include all workouts'), 'include all for date filters');
    await tap(find.text('Choose workouts'), 'collapse all-workout selection');
    await tap(find.byKey(const Key('rpe-range-week')), 'last seven days');
    await wait('seven-day report', () => hasRange(7));
    expect(
      chart().report.observations.any(
            (item) => item.instanceId == 'browser-progress-10',
          ),
      isFalse,
    );
    await tap(
        find.byKey(const Key('rpe-range-fortnight')), 'last fourteen days');
    await wait('fourteen-day report', () => hasRange(14));
    expect(
      chart().report.observations.any(
            (item) => item.instanceId == 'browser-progress-10',
          ),
      isTrue,
    );
    final day = DateTime(now.year, now.month, now.day - 2);
    final input = '${day.month}/${day.day}/${day.year}';
    await tap(find.byKey(const Key('rpe-custom-range')), 'custom dates');
    await tester.tap(find.byTooltip('Switch to input'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), input);
    await tester.enterText(find.byType(TextField).at(1), input);
    await tester.tap(find.text('OK'));
    await wait(
      'single-day report',
      () => hasRange(1),
    );
    await tester.pumpAndSettle();
    expect(
      chart().report.observations.map((item) => item.instanceId),
      ['browser-progress-2'],
    );
    await tap(find.byKey(const Key('rpe-interval-day')), 'daily RPE');
    await reveal(find.byKey(const Key('progress-rpe-lines')), 'daily timeline');
    expect(
      tester
          .widget<CustomPaint>(find.byKey(const Key('progress-rpe-lines')))
          .painter,
      isA<RpeChartPainter>()
          .having((painter) => painter.values, 'daily RPE', [9.0]),
    );
    await waits.captureAfterAssertions(
      'RPE Progress screenshot',
      () async => binding.takeScreenshot('athlete-rpe-progress'),
    );
  });
}
