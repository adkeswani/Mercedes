import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/exercises/data/exercise_template_repository.dart';
import 'package:stage5/features/exercises/presentation/exercise_providers.dart';
import 'package:stage5/features/exercises/presentation/exercise_quick_add_dialog.dart';
import 'package:stage5/features/exercises/presentation/exercise_list_screen.dart';
import 'package:stage5/features/library/presentation/library_providers.dart';

void main() {
  testWidgets('Quick add icon sits beside new instructions and opens the form',
      (tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        authStateProvider.overrideWith((ref) => Stream.value(_User('trainer'))),
        exerciseTemplatesProvider.overrideWith((ref) => Stream.value([])),
        libraryFoldersProvider.overrideWith((ref, type) => Stream.value([])),
      ],
      child: const MaterialApp(home: ExerciseListScreen()),
    ));
    await tester.pumpAndSettle();
    final quickAdd = find.byTooltip('Quick add');
    final create = find.byTooltip('New instructions');
    expect(find.text('Quick add'), findsNothing);
    expect(find.byType(FloatingActionButton), findsNWidgets(2));
    expect(tester.getCenter(quickAdd).dy, tester.getCenter(create).dy);
    expect(
        tester.getCenter(quickAdd).dx, lessThan(tester.getCenter(create).dx));
    expect(
        tester
            .widgetList<FloatingActionButton>(find.byType(FloatingActionButton))
            .map((button) => button.heroTag)
            .toSet(),
        hasLength(2));
    await tester.tap(quickAdd);
    await tester.pumpAndSettle();
    expect(find.byType(ExerciseQuickAddDialog), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
  });

  Future<void> open(
    WidgetTester tester,
    ExerciseTemplateRepository repository, {
    String signedInUserId = 'trainer',
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authStateProvider.overrideWith(
            (ref) => Stream.value(_User(signedInUserId)),
          ),
          exerciseTemplateRepositoryProvider.overrideWithValue(repository),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<int>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) =>
                      const ExerciseQuickAddDialog(userId: 'trainer'),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  Future<void> fill(WidgetTester tester) async {
    final fields = find.byType(TextFormField);
    final values = [
      ' First ',
      ' First description ',
      'Second',
      'Second description'
    ];
    for (var i = 0; i < values.length; i++) {
      await tester.ensureVisible(fields.at(i));
      await tester.pumpAndSettle();
      await tester.enterText(fields.at(i), values[i]);
      await tester.pumpAndSettle();
    }
  }

  testWidgets('creates normal editable instruction versions without videos',
      (tester) async {
    final firestore = FakeFirebaseFirestore();
    final repository = ExerciseTemplateRepository(firestore: firestore);
    await open(tester, repository);
    await fill(tester);
    await tester.tap(find.text('Create instructions'));
    await tester.pumpAndSettle();

    expect(
      find.byType(ExerciseQuickAddDialog),
      findsNothing,
      reason: find
          .byType(Text)
          .evaluate()
          .map((e) => (e.widget as Text).data)
          .join(' | '),
    );
    final headers = await firestore.collection('exerciseTemplates').get();
    expect(headers.docs, hasLength(2));
    for (final header in headers.docs) {
      final instruction = await repository.getById(header.id);
      expect(instruction!.ownerId, 'trainer');
      expect(instruction.currentVersion, 1);
      expect(instruction.instructions, instruction.description);
      expect(instruction.videoUrl, isNull);
    }
    final first = await repository.getById(headers.docs.first.id);
    await repository.update(
      id: first!.id,
      name: first.name,
      description: first.description,
      instructions: 'Updated instructions',
      videoUrl: 'https://example.com/video.mp4',
      userId: 'trainer',
    );
    final edited = await repository.getById(first.id);
    expect(edited!.currentVersion, 2);
    expect(edited.instructions, 'Updated instructions');
    expect(edited.videoUrl, 'https://example.com/video.mp4');
  });

  testWidgets('validates all rows before creating any instructions',
      (tester) async {
    final firestore = FakeFirebaseFirestore();
    await open(
      tester,
      ExerciseTemplateRepository(firestore: firestore),
    );
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'First');
    await tester.enterText(fields.at(1), 'Description');
    await tester.tap(find.text('Create instructions'));
    await tester.pumpAndSettle();

    expect(find.text('Required'), findsNWidgets(2));
    expect(
      (await firestore.collection('exerciseTemplates').get()).docs,
      isEmpty,
    );
  });

  testWidgets('rejects creation if the active account no longer owns the form',
      (tester) async {
    final firestore = FakeFirebaseFirestore();
    await open(
      tester,
      ExerciseTemplateRepository(firestore: firestore),
      signedInUserId: 'other-user',
    );
    await fill(tester);
    await tester.tap(find.text('Create instructions'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Your account changed'), findsOneWidget);
    expect(find.byType(TextFormField), findsNWidgets(4));
    expect(
      (await firestore.collection('exerciseTemplates').get()).docs,
      isEmpty,
    );
  });

  testWidgets(
      'retains unsaved rows after failure and never resubmits successes',
      (tester) async {
    final repository = _FailingRepository();
    await open(tester, repository);
    await fill(tester);
    await tester.tap(find.text('Create instructions'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('1 created.'),
      findsOneWidget,
      reason: find
          .byType(Text)
          .evaluate()
          .map((e) => (e.widget as Text).data)
          .join(' | '),
    );
    expect(find.byType(TextFormField), findsNWidgets(2));
    expect(find.text('Second'), findsOneWidget);
    expect(find.text('Second description'), findsOneWidget);
    expect(find.textContaining('Save failed'), findsNothing);
    expect(find.textContaining('Could not create the next instruction.'),
        findsOneWidget);
    expect(find.textContaining('Only unsaved rows remain. Retry to continue.'),
        findsOneWidget);

    await tester.tap(find.text('Create instructions'));
    await tester.pumpAndSettle();
    expect(find.byType(ExerciseQuickAddDialog), findsNothing);
    expect(repository.submittedNames, ['First', 'Second', 'Second']);
  });

  testWidgets('adds and removes rows without losing remaining input',
      (tester) async {
    final firestore = FakeFirebaseFirestore();
    await open(tester, ExerciseTemplateRepository(firestore: firestore));
    await fill(tester);
    await tester.ensureVisible(find.text('Add another instruction'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add another instruction'));
    await tester.pumpAndSettle();
    expect(find.byType(TextFormField), findsNWidgets(6));
    await tester.ensureVisible(find.byTooltip('Remove instruction').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Remove instruction').first);
    await tester.pumpAndSettle();
    expect(find.byType(TextFormField), findsNWidgets(4));
    expect(find.text('Second'), findsOneWidget);
    expect(find.text('Second description'), findsOneWidget);
  });
}

class _User extends Fake implements User {
  _User(this.uid);

  @override
  final String uid;
}

class _FailingRepository extends Fake implements ExerciseTemplateRepository {
  final submittedNames = <String>[];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #create) {
      submittedNames.add(invocation.namedArguments[#name] as String);
      if (submittedNames.length == 2) {
        return Future<String>.error(StateError('Save failed'));
      }
      return Future<String>.value('instruction-${submittedNames.length}');
    }
    return super.noSuchMethod(invocation);
  }
}
