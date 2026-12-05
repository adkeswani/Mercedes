import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:stage5/app.dart';
import 'package:stage5/core/browser_smoke_config.dart';
import 'package:stage5/main.dart' as app;
import 'support/browser_test_wait.dart';
import 'support/router_test_utils.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('numeric completion and temporary activity progress',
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
            scrollable: find.byType(Scrollable).first);
        await tester.ensureVisible(complete);
        await tester.pumpAndSettle();
        await tester.tap(complete);
      });
      await wait(
          'completed confirmation', find.textContaining('Workout completed'));
    }
    mountedAppRouter(tester).go('/athlete/progress');
    await wait('activity hub link',
        find.byKey(const Key('progress-category-activity')));
    await tester.tap(find.byKey(const Key('progress-category-activity')));
    if (role == BrowserSmokeIdentityRole.trainer) {
      await wait('trainer own empty activity history',
          find.text('No completed activities in this date range.'));
    } else {
      await wait('activity selection', find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('activity-chart-weight')), findsNothing);
      await tester.tap(find.widgetWithText(
          CheckboxListTile, 'Browser Trainer Exercise'));
      await tester.pumpAndSettle();
      final chart = find.byKey(const Key('activity-chart-weight'));
      await tester.scrollUntilVisible(chart, 250,
          scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(chart);
      expect(chart, findsOneWidget);
      expect(find.text('Weight (lb)'), findsOneWidget);
    }
    await waits.captureAfterAssertions('activity progress screenshot',
        () async {
      await binding.takeScreenshot('${role.name}-activity-progress');
    });
  });
}
