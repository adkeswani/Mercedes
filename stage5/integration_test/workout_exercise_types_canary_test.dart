import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';

import 'package:stage5/app.dart';
import 'package:stage5/core/browser_smoke_config.dart';
import 'package:stage5/features/workouts/presentation/workout_completion_screen.dart';
import 'package:stage5/features/workouts/presentation/workout_timer_widget.dart';
import 'package:stage5/main.dart' as app;

import 'support/browser_test_wait.dart';
import 'support/exercise_type_screenshots.dart';
import 'support/list_test_utils.dart';
import 'support/router_test_utils.dart';

const _testFile = 'integration_test/workout_exercise_types_canary_test.dart';
const _artifactPath = String.fromEnvironment(
  'BROWSER_TEST_ARTIFACT_PATH',
  defaultValue: '<not provided>',
);

/// Deterministic workout seeded by tool/run-browser-login-smoke.ps1 with
/// one block of each exercise type: standard (reps/sets/weight), timed
/// (duration), climbing route (attempts/sent), and AMRAP (rounds
/// completed within a time cap).
const _workoutInstanceId = 'browser-exercise-types-workout';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'athlete fills in and completes a workout covering all exercise types',
    (tester) async {
      final waits = BrowserTestWaitContext(
        identity: browserSmokeConfig.identityRole?.name ?? 'unconfigured',
        testFile: _testFile,
        artifactPath: _artifactPath,
        currentRoute: () => _currentRoute(tester),
      );
      await waits.runStep(
        'initialize Firebase emulators',
        app.initializeMercedesApp,
        timeout: const Duration(seconds: 30),
      );
      await waits.runStep(
        'pump initial application',
        () => tester.pumpWidget(
          const ProviderScope(child: MercedesApp()),
        ),
      );

      await _waitFor(
        tester,
        waits,
        find.byKey(browserSmokeLoginButtonKey),
        step: 'local emulator login button',
      );
      await waits.runStep(
        'submit local emulator login',
        () => tester.tap(find.byKey(browserSmokeLoginButtonKey)),
      );
      await _waitFor(
        tester,
        waits,
        find.byKey(authenticatedAppEntryKey),
        step: 'authenticated athlete workspace',
        timeout: const Duration(seconds: 30),
      );

      final appContext = tester.element(find.byKey(authenticatedAppEntryKey));
      GoRouter.of(appContext).go(
        '/athlete/workouts/$_workoutInstanceId',
      );
      await _waitFor(
        tester,
        waits,
        find.byKey(WorkoutCompletionScreen.titleKey),
        step: 'exercise-types workout completion screen',
        timeout: const Duration(seconds: 30),
      );

      // Standard exercise: individual set fields, visible without
      // scrolling since it is the first card.
      await _waitFor(
        tester,
        waits,
        find.text('Browser Trainer Exercise'),
        step: 'standard exercise card',
      );
      await waits.runStep(
        'enter standard exercise actuals',
        () async {
          final reps = find.widgetWithText(TextField, 'Reps');
          final weight = find.widgetWithText(TextField, 'Weight (lb)');
          expect(reps, findsNWidgets(3));
          for (var i = 0; i < 3; i++) {
            await tester.ensureVisible(reps.at(i));
            await tester.pumpAndSettle();
            await tester.enterText(reps.at(i), '${i == 2 ? 0 : 10 - i}');
            await tester.enterText(weight.at(i), i == 0 ? '' : '${20 + i * 5}');
          }
          // Finish the web text-input session before opening the timer dialog.
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pump();
          for (var i = 0; i < 3; i++) {
            expect(
              tester.widget<TextField>(reps.at(i)).controller!.text,
              '${i == 2 ? 0 : 10 - i}',
            );
            expect(
              tester.widget<TextField>(weight.at(i)).controller!.text,
              i == 0 ? '' : '${20 + i * 5}',
            );
          }
        },
      );

      // Timed exercise: duration-in-seconds field.
      await waits.runStep(
        'scroll to timed exercise card',
        () => tester.scrollUntilVisible(
          find.text('Plank Hold'),
          300,
          scrollable: find.byType(Scrollable).first,
        ),
      );
      await waits.runStep(
        'override timed exercise countdown without changing prescription',
        () async {
          final timer = find.byKey(const ValueKey('work-timer-slot-timed'));
          await tester.scrollUntilVisible(
            timer,
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          final prescribed =
              tester.widget<WorkoutTimerWidget>(timer).targetSeconds;
          await tester.tap(find.descendant(
            of: timer,
            matching: find.byTooltip('Change work timer duration'),
          ));
          await _waitFor(
            tester,
            waits,
            find.byType(AlertDialog),
            step: 'timer duration editor',
          );
          await tester.enterText(
            find.widgetWithText(TextFormField, 'Duration (seconds)'),
            '45',
          );
          await tester.tap(find.text('Apply'));
          await _waitForAbsent(
            tester,
            waits,
            find.byType(AlertDialog),
            step: 'timer duration editor dismissed',
          );
          expect(
            find.descendant(of: timer, matching: find.text('0:45')),
            findsOneWidget,
          );
          expect(
            tester.widget<WorkoutTimerWidget>(timer).targetSeconds,
            prescribed,
          );
        },
      );
      await waits.captureAfterAssertions('capture adjustable workout timer',
          () async {
        await binding.takeScreenshot('athlete-configurable-workout-timer');
      });
      await waits.runStep(
        'enter timed exercise actual',
        () => tester.enterText(
          find.widgetWithText(TextField, 'Duration (seconds)'),
          '35',
        ),
      );

      // Climbing route: attempts field plus a "sent the route" checkbox.
      await waits.runStep(
        'scroll to climbing exercise card',
        () => tester.scrollUntilVisible(
          find.text('Boulder Problem'),
          300,
          scrollable: find.byType(Scrollable).first,
        ),
      );
      await waits.runStep(
        'enter climbing exercise actuals',
        () async {
          await tester.enterText(
            find.widgetWithText(TextField, 'Attempts'),
            '4',
          );
          await tester.scrollUntilVisible(
            find.byType(Checkbox),
            300,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byType(Checkbox));
          await tester.pump();
        },
      );

      // AMRAP: time-cap countdown timer plus a "rounds completed" field.
      await waits.runStep(
        'scroll to AMRAP exercise card',
        () => tester.scrollUntilVisible(
          find.text('Burpee Round'),
          300,
          scrollable: find.byType(Scrollable).first,
        ),
      );
      await waits.runStep(
        'enter AMRAP exercise actual',
        () => tester.enterText(
          find.widgetWithText(TextField, 'Rounds completed'),
          '7',
        ),
      );

      await waits.runStep(
        'reveal completion controls',
        () async {
          FocusManager.instance.primaryFocus?.unfocus();
          tester.binding.focusedEditable = null;
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            find.text('Mark as Completed'),
            300,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
        },
      );
      await waits.runStep(
        'reject blank weight and reveal its inline error',
        () async {
          final completeButton =
              find.widgetWithText(FilledButton, 'Mark as Completed');
          await waits.waitForCondition(
            condition: 'completion button ready for validation',
            isSatisfied: () =>
                completeButton.hitTestable().evaluate().isNotEmpty &&
                tester.widget<FilledButton>(completeButton).onPressed != null,
            pump: () async {
              await Future<void>.delayed(const Duration(milliseconds: 100));
              await tester.pump();
            },
          );
          await tester.tap(completeButton);
          await tester.pumpAndSettle();
          expect(find.byKey(WorkoutCompletionScreen.titleKey), findsOneWidget,
              reason: 'Invalid input must keep the completion screen open.');
          final weight =
              find.byKey(const ValueKey('set-weight-slot-standard-0'));
          await binding.takeScreenshot('athlete-workout-validation');
          await waits.waitForCondition(
            condition: 'invalid weight automatically scrolled into view',
            isSatisfied: () =>
                weight.evaluate().isNotEmpty &&
                weight.hitTestable().evaluate().isNotEmpty &&
                tester.widget<TextField>(weight).decoration!.errorText != null,
            pump: () async {
              await Future<void>.delayed(const Duration(milliseconds: 100));
              await tester.pump();
            },
            details: () => tester
                .widgetList<Text>(find.byType(Text))
                .map((text) => text.data)
                .whereType<String>()
                .join(' | '),
          );
          expect(tester.widget<TextField>(weight).controller!.text, '');
          expect(tester.widget<TextField>(weight).decoration!.errorText,
              'Enter weight (lb)');
          await tester.enterText(weight, '20');
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pumpAndSettle();
          expect(
              tester.widget<TextField>(weight).decoration!.errorText, isNull);
          await waits.waitForCondition(
            condition: 'expected validation message dismissed',
            isSatisfied: () => find
                .byKey(const Key('workout-completion-error'))
                .evaluate()
                .isEmpty,
            pump: () => tester.pump(const Duration(milliseconds: 100)),
          );
          await tester.scrollUntilVisible(
            find.text('Mark as Completed'),
            300,
            scrollable: find.byType(Scrollable).first,
          );
        },
        timeout: const Duration(seconds: 40),
      );
      await waits.runStep(
        'submit workout completion',
        () => tester.tap(find.text('Mark as Completed')),
      );
      await _waitForAbsent(
        tester,
        waits,
        find.byKey(WorkoutCompletionScreen.titleKey),
        step: 'completed workout navigation',
        timeout: const Duration(seconds: 30),
      );
      expect(
        find.textContaining('permission'),
        findsNothing,
        reason: 'A permission-denied error indicates the completion '
            'workflow regressed.',
      );

      final slotResults = await waits.runStep(
        'verify slot results in Firestore',
        () => FirebaseFirestore.instance
            .collection('workoutInstances')
            .doc(_workoutInstanceId)
            .collection('slotResults')
            .get(),
      );
      final bySlotId = {
        for (final doc in slotResults.docs) doc.id: doc.data(),
      };
      expect(
        bySlotId.keys,
        containsAll(<String>[
          'slot-standard',
          'slot-timed',
          'slot-climbing',
          'slot-amrap',
        ]),
      );
      expect(bySlotId['slot-standard']?['setResults'], '10:20|9:25|0:30');
      expect(bySlotId['slot-standard']?['reps'], isNull);
      expect(bySlotId['slot-standard']?['weight'], isNull);
      expect(bySlotId['slot-timed']?['durationSeconds'], 35);
      expect(bySlotId['slot-climbing']?['attempts'], 4);
      expect(bySlotId['slot-climbing']?['sent'], isTrue);
      expect(bySlotId['slot-amrap']?['roundsCompleted'], 7);

      final instance = await waits.runStep(
        'verify workout instance marked completed',
        () => FirebaseFirestore.instance
            .collection('workoutInstances')
            .doc(_workoutInstanceId)
            .get(),
      );
      expect(instance.data()?['status'], 'completed');

      mountedAppRouter(tester).go('/athlete/workouts/$_workoutInstanceId');
      await _waitFor(
        tester,
        waits,
        find.byKey(WorkoutCompletionScreen.titleKey),
        step: 'immutable exercise-types completion details',
      );
      await waits.captureAfterAssertions('capture exercise-type screenshots',
          () async {
        final scrollable = find
            .descendant(
              of: find.byKey(WorkoutCompletionScreen.listKey),
              matching: find.byType(Scrollable),
            )
            .first;
        for (final target in exerciseTypeScreenshotTargets) {
          await revealListTarget(
            tester,
            find.descendant(
              of: find.byKey(ValueKey(target.slotId)),
              matching: find.text(target.title),
            ),
            scrollable: scrollable,
          );
          await Scrollable.ensureVisible(
            tester.element(find.byKey(ValueKey(target.slotId))),
            alignment: 1,
          );
          await tester.pumpAndSettle();
          await binding.takeScreenshot(target.name);
        }
        await revealListTarget(
          tester,
          find.text('Completion Details'),
          scrollable: scrollable,
        );
        await tester.pumpAndSettle();
        await binding.takeScreenshot(exerciseTypesCompletionScreenshot);
      });
    },
    skip: browserSmokeConfig.identityRole != BrowserSmokeIdentityRole.athlete,
  );
}

Future<void> _waitFor(
  WidgetTester tester,
  BrowserTestWaitContext waits,
  Finder finder, {
  required String step,
  Duration timeout = const Duration(seconds: 20),
}) {
  return waits.waitForCondition(
    condition: step,
    isSatisfied: () => finder.evaluate().isNotEmpty,
    pump: () => tester.pump(const Duration(milliseconds: 100)),
    timeout: timeout,
    details: () => 'Visible text: ${_visibleText()}',
  );
}

Future<void> _waitForAbsent(
  WidgetTester tester,
  BrowserTestWaitContext waits,
  Finder finder, {
  required String step,
  Duration timeout = const Duration(seconds: 20),
}) {
  return waits.waitForCondition(
    condition: step,
    isSatisfied: () => finder.evaluate().isEmpty,
    pump: () async {
      await tester.pump(const Duration(milliseconds: 100));
      final errors = find.byKey(const Key('workout-completion-error'));
      expect(
        errors,
        findsNothing,
        reason: errors.evaluate().map((e) => (e.widget as Text).data).join(),
      );
    },
    timeout: timeout,
    details: () => 'Visible text: ${_visibleText()}',
  );
}

String _visibleText() {
  return find
      .byType(Text)
      .evaluate()
      .map((element) => (element.widget as Text).data)
      .whereType<String>()
      .where((text) => text.isNotEmpty)
      .take(20)
      .join(' | ');
}

String _currentRoute(WidgetTester tester) {
  final navigators = find.byType(Navigator);
  if (navigators.evaluate().isEmpty) {
    return '<application not mounted>';
  }
  return GoRouter.of(
    tester.element(navigators.first),
  ).routeInformationProvider.value.uri.toString();
}
