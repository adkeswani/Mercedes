import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:stage5/app.dart';
import 'package:stage5/core/browser_smoke_config.dart';
import 'package:stage5/features/progress/presentation/spider_profile_chart.dart';
import 'package:stage5/features/progress/presentation/spider_profiles_screen.dart';
import 'package:stage5/main.dart' as app;

import 'support/browser_test_wait.dart';
import 'support/router_test_utils.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
      'athlete workspace profiles save explicitly and survive navigation',
      (tester) async {
    final role = browserSmokeConfig.identityRole!;
    final waits = BrowserTestWaitContext(
      identity: role.name,
      testFile: 'integration_test/spider_profiles_canary_test.dart',
      artifactPath: const String.fromEnvironment('BROWSER_TEST_ARTIFACT_PATH'),
      currentRoute: () => mountedAppRouter(tester)
          .routeInformationProvider
          .value
          .uri
          .toString(),
    );
    Future<void> wait(String condition, bool Function() satisfied) =>
        waits.waitForCondition(
          condition: condition,
          isSatisfied: () {
            final errors = find.textContaining('Could not ');
            if (errors.evaluate().isNotEmpty) {
              throw StateError(tester.widget<Text>(errors.first).data!);
            }
            return satisfied();
          },
          pump: () async {
            await Future<void>.delayed(const Duration(milliseconds: 100));
            await tester.pump();
          },
          details: () => tester
              .widgetList<Text>(find.byType(Text))
              .map((text) => text.data ?? '')
              .join(' | '),
        );
    Future<void> tap(Finder finder) async {
      await wait(
        'control mounted: $finder',
        () => finder.evaluate().isNotEmpty,
      );
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Future<void> enter(Key key, String value) async {
      final finder = find.byKey(key);
      FocusManager.instance.primaryFocus?.unfocus();
      // Reconnect when editing the same field after Save unfocuses it.
      tester.binding.focusedEditable = null;
      await tester.pumpAndSettle();
      await tester.ensureVisible(finder);
      await tester.enterText(finder, value);
      await tester.pumpAndSettle();
      expect(tester.widget<TextFormField>(finder).controller!.text, value,
          reason: 'Edited $key');
    }

    await app.initializeMercedesApp();
    await tester.pumpWidget(const ProviderScope(child: MercedesApp()));
    await wait(
      'login ready',
      () => find.byKey(browserSmokeLoginButtonKey).evaluate().isNotEmpty,
    );
    await tap(find.byKey(browserSmokeLoginButtonKey));
    await wait(
      'authenticated',
      () => find.byKey(authenticatedAppEntryKey).evaluate().isNotEmpty,
    );
    mountedAppRouter(tester).go('/athlete/progress');
    await tester.pumpAndSettle();
    await tap(find.byKey(const Key('progress-category-profiles')));
    await wait(
      'profiles loaded',
      () => find.byKey(const Key('spider-profile-add')).evaluate().isNotEmpty,
    );
    await tap(find.byKey(const Key('spider-profile-add')));
    final name = 'Browser profile ${role.name}';
    await enter(const Key('spider-profile-name'), name);
    for (var i = 0; i < 3; i++) {
      await enter(
        Key('spider-axis-name-$i'),
        ['Strength', 'Technique', 'Endurance'][i],
      );
      await enter(Key('spider-axis-value-$i'), ['2.5', '0', '-1'][i]);
    }
    await tap(find.byKey(const Key('spider-profile-save')));
    expect(find.text('Use 0 or more'), findsOneWidget);
    await enter(const Key('spider-axis-value-2'), '21');
    expect(find.text('Use 0 or more'), findsNothing);
    await tap(find.byKey(const Key('spider-profile-save')));
    await wait(
      'profile saved',
      () =>
          find.byType(SpiderProfileEditor).evaluate().isEmpty &&
          find.byType(SpiderProfileChart).evaluate().isNotEmpty,
    );
    expect(find.text('Scale: 0 to 50'), findsOneWidget);
    final profile = tester
        .widget<SpiderProfileChart>(find.byType(SpiderProfileChart))
        .profile;
    expect(profile.axes[1].value, 0);
    await tap(find.byKey(Key('spider-edit-${profile.id}')));
    await enter(const Key('spider-axis-value-0'), '101');
    await tap(find.widgetWithText(TextButton, 'Cancel'));
    expect(find.text('Scale: 0 to 50'), findsOneWidget);
    await tap(find.byKey(Key('spider-edit-${profile.id}')));
    await enter(const Key('spider-axis-value-0'), '101');
    await tap(find.byKey(const Key('spider-profile-save')));
    await wait(
      'updated profile',
      () => find.text('Scale: 0 to 200').evaluate().isNotEmpty,
    );
    mountedAppRouter(tester).go('/athlete/progress');
    await tester.pumpAndSettle();
    await tap(find.byKey(const Key('progress-category-profiles')));
    await wait(
      'persisted profile',
      () => find.text('Scale: 0 to 200').evaluate().isNotEmpty,
    );
    expect(find.text(name), findsOneWidget);
    await waits.captureAfterAssertions(
      'desktop spider profile',
      () => binding.takeScreenshot('${role.name}-spider-profile'),
    );
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpAndSettle();
    await tap(find.byKey(Key('spider-edit-${profile.id}')));
    await enter(const Key('spider-axis-value-0'), '20.5');
    await tap(find.byKey(const Key('spider-add-axis')));
    await enter(const Key('spider-axis-name-3'), 'Mobility');
    await enter(const Key('spider-axis-value-3'), '3.5');
    await tap(find.byKey(const Key('spider-profile-save')));
    await wait(
      'mobile saved profile',
      () => find.text('Scale: 0 to 50').evaluate().isNotEmpty,
    );
    expect(
        tester
            .widget<SpiderProfileChart>(find.byType(SpiderProfileChart))
            .profile
            .axes,
        hasLength(4));
    await tap(find.byKey(Key('spider-edit-${profile.id}')));
    await tap(find.byKey(const Key('spider-remove-axis-3')));
    await tap(find.byKey(const Key('spider-profile-save')));
    await wait(
        'mobile axis removed',
        () =>
            find.byType(SpiderProfileEditor).evaluate().isEmpty &&
            tester
                    .widget<SpiderProfileChart>(find.byType(SpiderProfileChart))
                    .profile
                    .axes
                    .length ==
                3);
    await waits.captureAfterAssertions(
      'mobile spider profile',
      () => binding.takeScreenshot('${role.name}-mobile-spider-profile'),
    );
    await tap(find.byKey(Key('spider-delete-${profile.id}')));
    await tap(find.widgetWithText(FilledButton, 'Delete'));
    await wait(
      'deleted profile',
      () => find.byType(SpiderProfileChart).evaluate().isEmpty,
    );
  });
}
