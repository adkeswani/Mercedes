import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:stage5/app.dart';
import 'package:stage5/core/browser_smoke_config.dart';
import 'package:stage5/core/web_workspace/web_workspace_mode.dart';
import 'package:stage5/features/auth/presentation/web_workspace_shell.dart';
import 'package:stage5/features/exercises/data/exercise_template_repository.dart';
import 'package:stage5/features/exercises/domain/exercise_template.dart';
import 'package:stage5/features/exercises/presentation/exercise_quick_add_dialog.dart';
import 'package:stage5/main.dart' as app;

import 'support/browser_test_wait.dart';
import 'support/router_test_utils.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Quick add creates multiple instructions that remain editable',
      (tester) async {
    final identity = browserSmokeConfig.identityRole!.name;
    final waits = BrowserTestWaitContext(
      identity: identity,
      testFile: 'integration_test/instruction_quick_add_canary_test.dart',
      artifactPath: const String.fromEnvironment('BROWSER_TEST_ARTIFACT_PATH'),
      currentRoute: () => mountedAppRouter(tester)
          .routeInformationProvider
          .value
          .uri
          .toString(),
    );
    Future<void> wait(String condition, bool Function() ready) =>
        waits.waitForCondition(
          condition: condition,
          isSatisfied: ready,
          pump: () => tester.pump(const Duration(milliseconds: 100)),
        );
    Future<void> tap(Finder finder) async {
      await wait(
          'control mounted: $finder', () => finder.evaluate().isNotEmpty);
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await wait('control ready: $finder',
          () => finder.hitTestable().evaluate().isNotEmpty);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await waits.runStep('initialize app', app.initializeMercedesApp,
        timeout: const Duration(seconds: 30));
    await tester.pumpWidget(const ProviderScope(child: MercedesApp()));
    await wait('login control',
        () => find.byKey(browserSmokeLoginButtonKey).evaluate().isNotEmpty);
    await tester.tap(find.byKey(browserSmokeLoginButtonKey));
    await wait('authenticated app',
        () => find.byKey(authenticatedAppEntryKey).evaluate().isNotEmpty);
    final trainerMode = find.descendant(
      of: find.byKey(webWorkspaceModeSwitcherKey),
      matching: find.text(WebWorkspaceMode.trainer.label),
    );
    await wait('workspace switch', () => trainerMode.evaluate().isNotEmpty);
    await tester.tap(trainerMode);
    mountedAppRouter(tester).go('/trainer/exercises');
    await wait('Quick add control',
        () => find.byTooltip('Quick add').evaluate().isNotEmpty);
    await tap(find.byTooltip('Quick add'));
    await tap(find.text('Create instructions'));
    expect(find.text('Required'), findsNWidgets(4));
    await tap(find.text('Add another instruction'));
    expect(find.byType(TextFormField), findsNWidgets(6));

    final prefix =
        'Quick add $identity ${DateTime.now().microsecondsSinceEpoch}';
    final names = List.generate(3, (index) => '$prefix ${index + 1}');
    final descriptions =
        List.generate(3, (index) => 'Instructions for entry ${index + 1}.');
    Future<void> fillRows() async {
      for (var index = 0; index < names.length; index++) {
        for (final offset in [0, 1]) {
          final field = find.byType(TextFormField).at(index * 2 + offset);
          await tester.ensureVisible(field);
          await tester.pumpAndSettle();
          await tester.enterText(
            field,
            offset == 0 ? names[index] : descriptions[index],
          );
          await tester.pumpAndSettle();
        }
      }
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
    }

    await fillRows();
    await tap(find.text('Create instructions'));
    await wait('bulk creation completed',
        () => find.byType(ExerciseQuickAddDialog).evaluate().isEmpty);
    expect(find.text('3 instructions created'), findsOneWidget);

    final repository = ExerciseTemplateRepository();
    final uid = FirebaseAuth.instance.currentUser!.uid;
    var created = <ExerciseTemplate>[];
    var observedNames = <String>[];
    Object? readError;
    StackTrace? readStack;
    final subscription = repository.watchAll(uid).listen(
      (instructions) {
        observedNames =
            instructions.map((instruction) => instruction.name).toList();
        created = instructions
            .where((instruction) => names.contains(instruction.name))
            .toList();
      },
      onError: (Object error, StackTrace stack) {
        readError = error;
        readStack = stack;
      },
    );
    try {
      await waits.waitForCondition(
        condition: 'read created instructions from emulator',
        isSatisfied: () {
          if (readError != null) {
            Error.throwWithStackTrace(readError!, readStack!);
          }
          return created.length == names.length;
        },
        pump: () => tester.pump(const Duration(milliseconds: 100)),
        details: () => 'Expected names: $names; observed: $observedNames',
      );
    } finally {
      await subscription.cancel();
    }
    expect(created, hasLength(3));
    for (final instruction in created) {
      final index = names.indexOf(instruction.name);
      expect(instruction.ownerId, uid);
      expect(instruction.currentVersion, 1);
      expect(instruction.description, descriptions[index]);
      expect(instruction.instructions, descriptions[index]);
      expect(instruction.videoUrl, isNull);
      expect(instruction.mediaUrls, isEmpty);
    }

    final first = created.first;
    mountedAppRouter(tester).push('/exercises/${first.id}/edit');
    final nameField = find.widgetWithText(TextFormField, 'Name');
    await wait(
      'normal editor loads created instruction',
      () =>
          nameField.evaluate().isNotEmpty &&
          tester.widget<TextFormField>(nameField).controller?.text ==
              first.name,
    );
    await tester.enterText(nameField, '${first.name} edited');
    await tap(find.text('Save'));
    await wait('editor returned to library',
        () => find.byTooltip('Quick add').evaluate().isNotEmpty);
    final edited = await waits.runStep(
      'verify updated instruction version',
      () => repository.getById(first.id),
    );
    expect(edited!.name, '${first.name} edited');
    expect(edited.currentVersion, 2);
    expect(edited.instructions, first.instructions);
    expect(tester.takeException(), isNull);

    await waits.captureAfterAssertions('Quick add screenshots', () async {
      await tester.pumpAndSettle();
      await binding.takeScreenshot('$identity-quick-add-created-instructions');
      await tap(find.byTooltip('Quick add'));
      await tap(find.text('Add another instruction'));
      await fillRows();
      await tester.ensureVisible(find.byType(TextFormField).first);
      await tester.pumpAndSettle();
      await binding.takeScreenshot('$identity-quick-add-instructions-form');
      await tap(find.text('Close'));
    });
  });
}
