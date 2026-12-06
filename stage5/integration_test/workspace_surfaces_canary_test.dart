// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use

import 'dart:html' as html;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:stage5/app.dart';
import 'package:stage5/core/browser_smoke_config.dart';
import 'package:stage5/core/web_workspace/web_workspace_mode.dart';
import 'package:stage5/features/auth/presentation/home_screen.dart';
import 'package:stage5/features/auth/presentation/web_workspace_shell.dart';
import 'package:stage5/features/progress/presentation/climbing_progress_screen.dart';
import 'package:stage5/features/progress/presentation/progress_hub_screen.dart';
import 'package:stage5/features/trainer_dashboard/presentation/trainer_dashboard_providers.dart';
import 'package:stage5/features/workouts/data/workout_local_day.dart';
import 'package:stage5/main.dart' as app;

import 'support/browser_test_wait.dart';
import 'support/router_test_utils.dart';
import 'support/workspace_surface_scenarios.dart';

const _testFile = 'integration_test/workspace_surfaces_canary_test.dart';
const _artifactPath = String.fromEnvironment(
  'BROWSER_TEST_ARTIFACT_PATH',
  defaultValue: '<not provided>',
);

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'workspace surfaces retain populated content and screenshot coverage',
      (tester) async {
    final role = browserSmokeConfig.identityRole;
    expect(role, isNotNull);
    final identity = role!.name;
    var surfaceStatus = '';
    final waits = BrowserTestWaitContext(
      identity: identity,
      testFile: _testFile,
      artifactPath: _artifactPath,
      currentRoute: () => mountedAppRouter(tester)
          .routeInformationProvider
          .value
          .uri
          .toString(),
    );
    Future<void> wait(String label, bool Function() ready) =>
        waits.waitForCondition(
          condition: label,
          isSatisfied: ready,
          pump: () => tester.pump(const Duration(milliseconds: 100)),
          details: () =>
              '$surfaceStatus Visible: ${find.byType(Text).evaluate().map(
                    (element) => (element.widget as Text).data,
                  ).whereType<String>().take(25).join(' | ')}',
        );

    await waits.runStep(
      'initialize emulators',
      app.initializeMercedesApp,
      timeout: const Duration(seconds: 30),
    );
    await tester.pumpWidget(const ProviderScope(child: MercedesApp()));
    await wait(
      'emulator login',
      () => find.byKey(browserSmokeLoginButtonKey).evaluate().isNotEmpty,
    );
    await tester.tap(find.byKey(browserSmokeLoginButtonKey));
    await wait(
      'authenticated application',
      () => find.byKey(authenticatedAppEntryKey).evaluate().isNotEmpty,
    );
    final mode = role == BrowserSmokeIdentityRole.trainer
        ? WebWorkspaceMode.trainer
        : WebWorkspaceMode.athlete;
    final modeControl = find.descendant(
      of: find.byKey(webWorkspaceModeSwitcherKey),
      matching: find.text(mode.label),
    );
    await wait('workspace switcher', () => modeControl.evaluate().isNotEmpty);
    await tester.tap(modeControl);
    await wait('authenticated workspace identity', () {
      final body = html.document.body;
      return find.byKey(authenticatedAppEntryKey).evaluate().isNotEmpty &&
          body?.getAttribute('data-browser-smoke-authenticated') ==
              browserSmokeConfig.email &&
          body?.getAttribute('data-browser-smoke-workspace') == identity &&
          body?.getAttribute('data-browser-smoke-account-identity') ==
              'Browser Smoke ${role == BrowserSmokeIdentityRole.trainer ? 'Trainer' : 'Athlete'}';
    });
    expect(
      mountedAppRouter(tester).routeInformationProvider.value.uri.path,
      mode.initialLocation,
    );

    final semantics = tester.ensureSemantics();
    var coachingMutationsCompleted = false;
    try {
      if (role == BrowserSmokeIdentityRole.athlete) {
        await wait(
          'All includes today schedule',
          () =>
              find
                  .byKey(const Key('athlete-dashboard-section-todaysWorkouts'))
                  .evaluate()
                  .isNotEmpty &&
              find
                  .textContaining('Browser Calendar Workout')
                  .evaluate()
                  .isNotEmpty,
        );
        for (final category in ['completion', 'comment', 'reaction']) {
          await wait(
            'athlete All category $category',
            () => find
                .byKey(Key('athlete-dashboard-section-$category'))
                .evaluate()
                .isNotEmpty,
          );
        }
        expect(
            tester
                .widget<FilterChip>(
                    find.byKey(const Key('athlete-dashboard-filter-all')))
                .selected,
            isTrue);
        await wait(
          'new workout start action resolves to Begin',
          () =>
              find.widgetWithText(FilledButton, 'Begin').evaluate().isNotEmpty,
        );
        await tester.tap(
            find.byKey(const Key('athlete-dashboard-filter-todaysWorkouts')));
        await wait(
          'today filter keeps scheduled workout',
          () =>
              find
                  .textContaining('Browser Calendar Workout')
                  .evaluate()
                  .isNotEmpty &&
              find
                  .byKey(const Key('athlete-dashboard-section-completion'))
                  .evaluate()
                  .isEmpty,
        );
        await tester.tap(find.byKey(const Key('athlete-dashboard-filter-all')));
        await wait(
          'All restores schedule and activity groups',
          () =>
              find
                  .byKey(const Key('athlete-dashboard-section-completion'))
                  .evaluate()
                  .isNotEmpty &&
              find
                  .textContaining('Browser Calendar Workout')
                  .evaluate()
                  .isNotEmpty,
        );
      }

      final surfaces = role == BrowserSmokeIdentityRole.trainer
          ? trainerWorkspaceSurfaces
          : athleteWorkspaceSurfaces;

      Future<void> openSurface(WorkspaceSurfaceScenario surface) async {
        var expectedContent = surface.content;
        if (surface.marker == 'trainer-dashboard') {
          expectedContent =
              '${surface.content} | Completion: Browser Completed Workout';
          if (coachingMutationsCompleted) {
            expectedContent = expectedContent.replaceFirst(
              ' | Reaction:',
              ' | Reaction: \u{1f389} 1 | Comment: Browser dashboard comment | Reaction:',
            );
          }
        }
        mountedAppRouter(tester).go(surface.route);
        await wait('populated ${surface.route}', () {
          final attribute = 'data-browser-smoke-surface-${surface.marker}';
          final body = html.document.body;
          final state = body?.getAttribute(attribute);
          if (state != null && state != 'ready') {
            throw StateError('${surface.route} reported $state');
          }
          final content = body?.getAttribute('$attribute-content');
          surfaceStatus =
              '${surface.route} state=$state content="$content" expected="$expectedContent".';
          return mountedAppRouter(tester)
                      .routeInformationProvider
                      .value
                      .uri
                      .path ==
                  surface.route &&
              state == 'ready' &&
              (expectedContent == null || content == expectedContent);
        });
        for (final text in surface.visibleContent) {
          await wait(
            'visible $text on ${surface.route}',
            () => find.textContaining(text).evaluate().isNotEmpty,
          );
        }
        if (surface.marker == 'trainer-dashboard') {
          final scrollables = find.descendant(
            of: find.byKey(const Key('trainer-dashboard-feed')),
            matching: find.byType(Scrollable),
          );
          await wait(
            'mounted trainer dashboard feed',
            () => scrollables.evaluate().isNotEmpty,
          );
          final scrollable = scrollables.first;
          for (final category in [
            'completion',
            'comment',
            'reaction',
            'programEndingSoon',
          ]) {
            final heading =
                find.byKey(Key('trainer-dashboard-section-$category'));
            await waits.runStep(
              'scroll to trainer All category $category',
              () => tester.scrollUntilVisible(
                heading,
                250,
                scrollable: scrollable,
              ),
            );
            await wait(
              'trainer All category $category',
              () => heading.evaluate().isNotEmpty,
            );
          }
          tester.state<ScrollableState>(scrollable).position.jumpTo(0);
          await tester.pumpAndSettle();
        }
        if (surface.marker == 'athlete-calendar') {
          final day = find.byKey(
            ValueKey('calendar-day-${calendarDate(DateTime.now())}'),
          );
          await wait('current month day', () => day.evaluate().isNotEmpty);
          await tester.tap(day);
          await wait(
            'selected day workout',
            () => find.text('Browser Calendar Workout').evaluate().isNotEmpty,
          );
          expect(find.widgetWithText(FilledButton, 'Begin'), findsWidgets);
          expect(find.byTooltip('Workout actions'), findsWidgets);
          await tester.tapAt(const Offset(10, 10));
        }
        await waits.runStep(
          'render ${surface.route}',
          () => tester.pumpAndSettle(),
        );
        expect(find.textContaining('permission-denied'), findsNothing);
        expect(find.textContaining('You do not have access'), findsNothing);
        expect(find.textContaining('Something went wrong'), findsNothing);
      }

      Future<void> toggle(String label) async {
        await wait('accessible $label', () => _control(label) != null);
        _control(label)!.click();
        await tester.pumpAndSettle();
        final replacement = label.startsWith('Collapse ')
            ? label.replaceFirst('Collapse ', 'Expand ')
            : label.replaceFirst('Expand ', 'Collapse ');
        await wait(
          'accessible $replacement',
          () => _control(replacement) != null,
        );
      }

      if (role == BrowserSmokeIdentityRole.trainer) {
        await openSurface(trainerWorkspaceSurfaces.first);
        const instanceId = 'browser-unthreaded-workout';
        final firestore = FirebaseFirestore.instance;
        final trainerId = FirebaseAuth.instance.currentUser!.uid;
        final container =
            ProviderScope.containerOf(tester.element(find.byType(MercedesApp)));
        final repository = container.read(trainerDashboardRepositoryProvider);
        final workout =
            firestore.collection('workoutInstances').doc(instanceId);
        final before = (await workout.get()).data();
        final thread =
            firestore.collection('workoutDiscussionThreads').doc(instanceId);
        expect((await thread.get()).exists, isFalse);
        final anchor =
            thread.collection('threadMessages').doc('completion-activity');

        Future<void> react(String reactionId, bool selected) async {
          expect(
            await waits.runStep(
              'reaction $reactionId selected=$selected',
              () => repository.toggleReaction(
                trainerId: trainerId,
                workoutInstanceId: instanceId,
                reactionId: reactionId,
              ),
            ),
            selected,
          );
        }

        await react('strong', true);
        expect((await anchor.get()).data()?['body'], 'Workout completion');
        final anchorReaction = anchor.collection('reactions').doc(trainerId);
        expect((await anchorReaction.get()).data()?['reactionId'], 'strong');
        await react('celebrate', true);
        expect((await anchorReaction.get()).data()?['reactionId'], 'celebrate');
        await react('celebrate', false);
        expect((await anchorReaction.get()).exists, isFalse);

        await waits.runStep(
          'quick comment persisted',
          () => repository.addQuickComment(
            trainerId: trainerId,
            workoutInstanceId: instanceId,
            body: 'Browser dashboard comment',
          ),
        );
        final messages =
            await thread.collection('threadMessages').limit(100).get();
        final postedComment = messages.docs.singleWhere(
          (message) => message.id != 'completion-activity',
        );
        expect(postedComment.data()['body'], 'Browser dashboard comment');
        expect(postedComment.data()['authorId'], trainerId);
        await react('celebrate', true);
        expect((await anchorReaction.get()).exists, isFalse);
        expect(
          (await postedComment.reference
                  .collection('reactions')
                  .doc(trainerId)
                  .get())
              .data()?['reactionId'],
          'celebrate',
        );
        expect((await workout.get()).data(), before);
        coachingMutationsCompleted = true;
        container.invalidate(trainerDashboardProvider);
        await waits.runStep(
          'reload coaching activity',
          () => container.read(trainerDashboardProvider.future),
        );
      }

      for (final surface in surfaces) {
        await openSurface(surface);
        for (final control in surface.controls.entries) {
          await wait(
            'accessible ${control.key}',
            () => _control(control.key) != null,
          );
          final element = _control(control.key)!;
          expect(
            element.getAttribute('aria-disabled') == 'true' ||
                element.hasAttribute('disabled'),
            control.value,
            reason: '${control.key} disabled state',
          );
        }
        final collapse = surface.collapseControl;
        if (collapse != null) {
          await toggle(collapse);
          await toggle(collapse.replaceFirst('Collapse ', 'Expand '));
        }
      }

      Future<void> openDrawer() async {
        await wait('phone navigation button',
            () => find.byTooltip('Open navigation').evaluate().isNotEmpty);
        await tester.tap(find.byTooltip('Open navigation'));
        await tester.pumpAndSettle();
        await wait(
            'phone drawer',
            () =>
                find.byKey(webWorkspaceModeSwitcherKey).evaluate().isNotEmpty);
      }

      Future<void> openPhoneDestination(
          WebWorkspaceDestination destination) async {
        await openDrawer();
        final tile =
            find.byKey(Key('workspace-destination-${destination.name}'));
        await tester.ensureVisible(tile);
        await tester.tap(tile);
        await tester.pumpAndSettle();
        expect(mountedAppRouter(tester).routeInformationProvider.value.uri.path,
            destination.path);
        expect(find.byKey(webWorkspaceModeSwitcherKey), findsNothing);
        if (destination.mode == WebWorkspaceMode.trainer) {
          expect(find.text('Trainer workspace'), findsOneWidget);
        }
        expect(find.byType(NavigationRail), findsNothing);
        expect(find.byType(AppBar), findsOneWidget);
        await openDrawer();
        expect(tester.widget<ListTile>(tile).selected, isTrue);
        await tester.tapAt(const Offset(380, 400));
        await tester.pumpAndSettle();
      }

      Future<void> openClimbingCategory() async {
        await openPhoneDestination(WebWorkspaceDestination.athleteProgress);
        expect(find.byType(ProgressHubScreen), findsOneWidget);
        expect(find.byType(ClimbingProgressScreen), findsNothing);
        expect(find.text('Strength'), findsNothing);
        expect(find.text('Endurance'), findsNothing);
        await tester.tap(find.byKey(const Key('progress-category-climbing')));
        await tester.pumpAndSettle();
        expect(mountedAppRouter(tester).routeInformationProvider.value.uri.path,
            '/athlete/progress/climbing');
        expect(find.byType(ClimbingProgressScreen), findsOneWidget);
        expect(find.byTooltip('Refresh progress'), findsOneWidget);
        await openDrawer();
        expect(
            tester
                .widget<ListTile>(find
                    .byKey(const Key('workspace-destination-athleteProgress')))
                .selected,
            isTrue);
        await tester.tapAt(const Offset(380, 400));
        await tester.pumpAndSettle();
      }

      await binding.setSurfaceSize(const Size(390, 844));
      try {
        mountedAppRouter(tester).go(mode.initialLocation);
        await tester.pumpAndSettle();
        final mobileDestinations = WebWorkspaceDestination.forMode(mode);
        for (final destination in mobileDestinations) {
          await openPhoneDestination(destination);
          if (destination != WebWorkspaceDestination.athleteToday) {
            expect(find.byType(HomeScreenContent), findsNothing);
          } else {
            expect(find.text('Trainer Tools'), findsNothing);
            expect(find.text('Climbing progress'), findsNothing);
          }
        }
        await openDrawer();
        final otherMode = mode == WebWorkspaceMode.athlete
            ? WebWorkspaceMode.trainer
            : WebWorkspaceMode.athlete;
        await tester.tap(find.text(otherMode.label));
        await tester.pumpAndSettle();
        expect(mountedAppRouter(tester).routeInformationProvider.value.uri.path,
            otherMode.initialLocation);
        expect(find.byKey(webWorkspaceModeSwitcherKey), findsNothing);
        await openDrawer();
        for (final destination in WebWorkspaceDestination.forMode(otherMode)) {
          expect(find.byKey(Key('workspace-destination-${destination.name}')),
              findsOneWidget);
        }
        await tester.tap(find.text(mode.label));
        await tester.pumpAndSettle();
        expect(mountedAppRouter(tester).routeInformationProvider.value.uri.path,
            mode.initialLocation);
        if (role == BrowserSmokeIdentityRole.athlete) {
          await openClimbingCategory();
          mountedAppRouter(tester).go('/athlete/progress/climbing');
          await tester.pumpAndSettle();
          expect(find.byType(ClimbingProgressScreen), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      } finally {
        await binding.setSurfaceSize(null);
        await tester.pumpAndSettle();
      }

      // Capture only after all functional checks, so a screenshot handshake
      // cannot strand an unfinished scenario.
      await waits.captureAfterAssertions('workspace screenshots', () async {
        mountedAppRouter(tester).go(mode.initialLocation);
        await tester.pumpAndSettle();
        await binding.takeScreenshot('$identity-header-identity');
        if (role == BrowserSmokeIdentityRole.athlete) {
          await binding.takeScreenshot('athlete-dashboard');
        }
        for (final surface in surfaces) {
          await openSurface(surface);
          final collapse = surface.collapseControl;
          if (collapse != null) {
            await toggle(collapse);
            await binding.takeScreenshot('${surface.screenshot}-collapsed');
            await toggle(collapse.replaceFirst('Collapse ', 'Expand '));
          }
          await binding.takeScreenshot(surface.screenshot);
          if (surface.marker == 'athlete-calendar') {
            await tester.tap(
              find.byKey(
                ValueKey('calendar-day-${calendarDate(DateTime.now())}'),
              ),
            );
            await wait(
              'day screenshot workout',
              () => find.text('Browser Calendar Workout').evaluate().isNotEmpty,
            );
            await tester.pumpAndSettle();
            await binding.takeScreenshot('${surface.screenshot}-day');
            await tester.tapAt(const Offset(10, 10));
            await tester.pumpAndSettle();
          }
        }
        await binding.setSurfaceSize(const Size(390, 844));
        try {
          mountedAppRouter(tester).go(mode.initialLocation);
          await tester.pumpAndSettle();
          await binding.takeScreenshot('$identity-mobile-dashboard');
          await openDrawer();
          await binding.takeScreenshot('$identity-mobile-navigation');
          await tester.tapAt(const Offset(380, 400));
          await tester.pumpAndSettle();
          if (role == BrowserSmokeIdentityRole.athlete) {
            await openPhoneDestination(WebWorkspaceDestination.athleteProgress);
            await binding.takeScreenshot('athlete-mobile-progress-categories');
            await openClimbingCategory();
            await binding.takeScreenshot('athlete-mobile-climbing-progress');
          }
        } finally {
          await binding.setSurfaceSize(null);
          await tester.pumpAndSettle();
        }
      });
    } finally {
      semantics.dispose();
    }
  });
}

html.Element? _control(String label) {
  for (final element in html.document.querySelectorAll('[aria-label]')) {
    if ((element.getAttribute('aria-label') ?? '').contains(label)) {
      return element;
    }
  }
  return null;
}
