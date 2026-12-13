import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/exercises/data/exercise_template_repository.dart';
import 'package:stage5/features/exercises/presentation/exercise_media_widgets.dart';
import 'package:stage5/features/exercises/presentation/exercise_providers.dart';
import 'package:stage5/features/workouts/data/workout_completion_draft_repository.dart';
import 'package:stage5/features/workouts/data/workout_draft_client_id_store_contract.dart';
import 'package:stage5/features/workouts/data/workout_draft_local_store_contract.dart';
import 'package:stage5/features/workouts/data/workout_instance_repository.dart';
import 'package:stage5/features/workouts/data/workout_template_repository.dart';
import 'package:stage5/features/workouts/domain/workout_completion_draft.dart';
import 'package:stage5/features/workouts/domain/workout_draft_client_id.dart';
import 'package:stage5/features/workouts/presentation/workout_completion_screen.dart';
import 'package:stage5/features/workouts/presentation/workout_instance_providers.dart';
import 'package:stage5/features/workouts/presentation/workout_providers.dart';
import 'package:stage5/features/workouts/presentation/workout_timer_widget.dart';

void main() {
  late FakeFirebaseFirestore firestore;
  late _MemoryDraftStore localStore;
  late ProviderContainer container;

  setUp(() async {
    firestore = FakeFirebaseFirestore();
    localStore = _MemoryDraftStore();
    await _seedWorkout(firestore);
    container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith(
          (ref) => Stream.value(_FakeUser('athlete-1')),
        ),
        workoutInstanceRepositoryProvider.overrideWithValue(
          WorkoutInstanceRepository(firestore: firestore),
        ),
        workoutTemplateRepositoryProvider.overrideWithValue(
          WorkoutTemplateRepository(firestore: firestore),
        ),
        exerciseTemplateRepositoryProvider.overrideWithValue(
          ExerciseTemplateRepository(firestore: firestore),
        ),
        workoutDraftLocalStoreProvider.overrideWithValue(localStore),
        workoutCompletionDraftRepositoryProvider.overrideWithValue(
          WorkoutCompletionDraftRepository(
            firestore: firestore,
            localStore: localStore,
          ),
        ),
        workoutDraftClientIdProvider.overrideWithValue('test-tab'),
      ],
    );
    await container.read(authStateProvider.future);
  });

  tearDown(() => container.dispose());

  Future<void> pumpScreen(WidgetTester tester, {String id = 'instance-1'}) {
    return tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: WorkoutCompletionScreen(instanceId: id),
        ),
      ),
    );
  }

  testWidgets('shows explicit not-found state instead of spinning forever',
      (tester) async {
    await pumpScreen(tester, id: 'missing');
    await tester.pumpAndSettle();

    expect(find.text('Workout not found'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets(
      'discard confirms and waits for autosave before clearing progress',
      (tester) async {
    container.dispose();
    final gate = Completer<void>();
    container = ProviderContainer(overrides: [
      authStateProvider
          .overrideWith((ref) => Stream.value(_FakeUser('athlete-1'))),
      workoutInstanceRepositoryProvider
          .overrideWithValue(WorkoutInstanceRepository(firestore: firestore)),
      workoutTemplateRepositoryProvider
          .overrideWithValue(WorkoutTemplateRepository(firestore: firestore)),
      workoutDraftLocalStoreProvider.overrideWithValue(localStore),
      workoutCompletionDraftRepositoryProvider.overrideWithValue(
          _DelayedFirstSaveRepository(
              firestore: firestore, localStore: localStore, gate: gate)),
      workoutDraftClientIdProvider.overrideWithValue('test-tab'),
    ]);
    await container.read(authStateProvider.future);
    final router = GoRouter(
      initialLocation: '/athlete/workouts/instance-1',
      routes: [
        GoRoute(
            path: '/athlete/today',
            builder: (_, __) => const Scaffold(body: Text('Athlete Today'))),
        GoRoute(
            path: '/athlete/workouts/:instanceId',
            builder: (_, state) => WorkoutCompletionScreen(
                instanceId: state.pathParameters['instanceId']!)),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container, child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Progress to discard');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Discard progress'), 300,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard progress'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(localStore.value!.athleteNotes, 'Progress to discard');
    await tester.tap(find.text('Discard progress'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pump();
    expect(localStore.value, isNotNull);
    expect(find.text('Athlete Today'), findsNothing);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Athlete Today'), findsOneWidget);
    expect(localStore.value, isNull);
    final instance = firestore.collection('workoutInstances').doc('instance-1');
    expect((await instance.get()).data()!['status'], 'scheduled');
    expect(
        (await instance.collection('completionDrafts').doc('current').get())
            .exists,
        isFalse);
    await tester.pump(const Duration(seconds: 2));
    expect(localStore.value, isNull);
    router.go('/athlete/workouts/instance-1');
    await tester.pumpAndSettle();
    expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text, '');
    await tester.enterText(find.byType(TextField), 'Fresh workout progress');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(localStore.value!.draftEpoch, 1);
    expect(localStore.value!.athleteNotes, 'Fresh workout progress');
    expect(find.text('Saved'), findsOneWidget);
  });

  Future<void> changePrescribedSets(int sets) async {
    await _seedWorkoutWithExercises(firestore);
    final version = firestore
        .collection('workoutTemplates')
        .doc('workout-2')
        .collection('workoutTemplateVersions')
        .doc('1');
    final data = (await version.get()).data()!;
    final slots = data['slots'] as List;
    (slots.first as Map)['prescription']['sets'] = sets;
    await version.update({'slots': slots});
  }

  Future<void> changeToCircuit(int sets, int rounds) async {
    await changePrescribedSets(sets);
    final version = firestore
        .collection('workoutTemplates')
        .doc('workout-2')
        .collection('workoutTemplateVersions')
        .doc('1');
    final blocks = (await version.get()).data()!['blocks'] as List;
    (blocks.first as Map).addAll(<String, dynamic>{
      'type': 'circuit',
      'rounds': rounds,
      'restBetweenRoundsSeconds': 0,
    });
    await version.update({'blocks': blocks});
  }

  testWidgets('circuit seeds nine sets with round headings and restores edits',
      (tester) async {
    await changeToCircuit(3, 3);
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    for (var round = 1; round <= 3; round++) {
      expect(find.text('Round $round'), findsOneWidget);
    }
    for (var i = 0; i < 9; i++) {
      final reps = find.byKey(ValueKey('set-reps-slot-pushup-$i'));
      final weight = find.byKey(ValueKey('set-weight-slot-pushup-$i'));
      expect(tester.widget<TextField>(reps).controller!.text, '10');
      expect(tester.widget<TextField>(weight).controller!.text, '0');
    }
    final last = find.byKey(const ValueKey('set-reps-slot-pushup-8'));
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    await tester.enterText(last, '7');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(localStore.value!.slotInputs['slot-pushup']!['setInputs'],
        hasLength(9));
    await tester.ensureVisible(find.byTooltip('Remove set 9'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Remove set 9'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Round 1'), findsNothing);
    expect(localStore.value!.slotInputs['slot-pushup']!['setInputs'],
        hasLength(8));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('set-reps-slot-pushup-7')), findsOneWidget);
    expect(find.byKey(const ValueKey('set-reps-slot-pushup-8')), findsNothing);
    expect(find.text('Round 1'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('oversized circuit total shows an actionable error',
      (tester) async {
    await changeToCircuit(3, 17);
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    expect(find.textContaining('including circuit rounds'), findsOneWidget);
    expect(find.byKey(const ValueKey('set-reps-slot-pushup-0')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fifty set rows disable add until a row is removed',
      (tester) async {
    await changePrescribedSets(50);
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('set-reps-slot-pushup-49')), findsOneWidget);
    final add = find
        .ancestor(
            of: find.text('Add set'),
            matching: find.byWidgetPredicate((widget) => widget is TextButton))
        .first;
    expect(tester.widget<TextButton>(add).onPressed, isNull);
    expect(find.textContaining('Maximum 50 sets per exercise'), findsOneWidget);
    await tester.ensureVisible(find.byTooltip('Remove set 50'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Remove set 50'));
    await tester.pump();
    expect(tester.widget<TextButton>(add).onPressed, isNotNull);
    await tester.ensureVisible(add);
    await tester.pumpAndSettle();
    await tester.tap(add);
    await tester.pump();
    expect(tester.widget<TextButton>(add).onPressed, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets(
      'huge legacy prescription displays actionable error before row expansion',
      (tester) async {
    await changePrescribedSets(1000000000);
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    expect(find.textContaining('Ask the trainer to reduce'), findsOneWidget);
    expect(find.byKey(const ValueKey('set-reps-slot-pushup-0')), findsNothing);
    expect(tester.takeException(), isNull);
    expect(localStore.value, isNull);
  });

  testWidgets('stale device progress requires confirmation before discarding',
      (tester) async {
    final versions = firestore
        .collection('workoutTemplates')
        .doc('workout-1')
        .collection('workoutTemplateVersions');
    await versions.doc('2').set({
      ...(await versions.doc('1').get()).data()!,
      'versionNumber': 2,
    });
    localStore.value = _draftForTest(
      revision: 1,
      clientId: 'test-tab',
      notes: 'Offline notes',
    ).copyWith(workoutTemplateId: 'workout-1', workoutTemplateVersion: 1);
    await firestore
        .collection('workoutInstances')
        .doc('instance-1')
        .update({'workoutTemplateVersion': 2});
    await pumpScreen(tester);
    await tester.pumpAndSettle();
    expect(find.textContaining('Progress saved on this device is kept'),
        findsOneWidget);
    expect(find.textContaining('StateError'), findsNothing);
    expect(localStore.value?.athleteNotes, 'Offline notes');
    await tester.tap(find.text('Discard device progress'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(localStore.value?.athleteNotes, 'Offline notes');
    await tester.tap(find.text('Discard device progress'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(localStore.value, isNull);
    expect(find.byKey(WorkoutCompletionScreen.listKey), findsOneWidget);
  });

  testWidgets('an open editor cannot complete after its version is updated',
      (tester) async {
    await pumpScreen(tester);
    await tester.pumpAndSettle();
    await firestore
        .collection('workoutInstances')
        .doc('instance-1')
        .update({'workoutTemplateVersion': 2});
    final complete = find.text('Mark as Completed');
    await tester.scrollUntilVisible(complete, 250,
        scrollable: find.byType(Scrollable).last);
    await tester.tap(complete);
    await tester.pumpAndSettle();
    expect(find.textContaining('This workout has changed'), findsWidgets);
    expect(
        (await firestore.collection('workoutInstances').doc('instance-1').get())
            .data()!['status'],
        'scheduled');
  });

  testWidgets('phone exercises scroll continuously without losing input',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _seedWorkoutWithExercises(firestore);
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    final list = find.byKey(WorkoutCompletionScreen.listKey);
    final scrollable =
        find.descendant(of: list, matching: find.byType(Scrollable)).first;
    final firstSection =
        find.byKey(const ValueKey('exercise-section-slot-pushup'));
    expect(tester.getSize(firstSection).height,
        lessThan(tester.getSize(list).height));
    expect(find.text('Exercise 1 of 4'), findsOneWidget);
    expect(find.text('Next exercise'), findsNothing);
    expect(find.text('Review & complete'), findsNothing);
    expect(find.byKey(const ValueKey('exercise-separator-slot-pushup')),
        findsOneWidget);
    final sets = find.byKey(const ValueKey('set-reps-slot-pushup-0'));
    await tester.ensureVisible(sets);
    await tester.enterText(sets, '7');
    for (final slot in [
      'slot-pushup',
      'slot-boulder',
      'slot-plank',
      'slot-amrap'
    ]) {
      final card = find.byKey(ValueKey(slot));
      await tester.scrollUntilVisible(card, 200, scrollable: scrollable);
      await tester.pumpAndSettle();
      expect(card, findsOneWidget);
    }
    await tester.scrollUntilVisible(
        find.text('Rate of Perceived Exertion (RPE)'), 200,
        scrollable: scrollable);
    await tester.pumpAndSettle();
    expect(find.text('Rate of Perceived Exertion (RPE)').hitTestable(),
        findsOneWidget);
    await tester.scrollUntilVisible(sets, -200, scrollable: scrollable);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(sets).controller!.text, '7');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets(
      'unfinished numeric activity inputs survive reload without defaulting',
      (tester) async {
    await _seedWorkoutWithExercises(firestore);
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    final reps = find.widgetWithText(TextField, 'Reps').first;
    final weight = find.widgetWithText(TextField, 'Weight (lb)').first;
    await tester.enterText(reps, '8-');
    await tester.enterText(weight, '');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(localStore.value!.slotInputs['slot-pushup']!['setInputs'][0]['reps'],
        '8-');
    expect(
        localStore.value!.slotInputs['slot-pushup']!['setInputs'][0]['weight'],
        '');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(reps).controller!.text, '8-');
    expect(tester.widget<TextField>(weight).controller!.text, '');
    final complete = find.text('Mark as Completed');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.scrollUntilVisible(complete, 250,
        scrollable: find
            .descendant(
              of: find.byKey(WorkoutCompletionScreen.listKey),
              matching: find.byType(Scrollable),
            )
            .first);
    await tester.tap(complete);
    await tester.pumpAndSettle();
    expect(
      (await firestore.collection('workoutInstances').doc('instance-2').get())
          .data()!['status'],
      'scheduled',
    );
    expect(find.textContaining('whole number'), findsWidgets);
  });

  testWidgets('newer generic draft restoration updates visible controllers',
      (tester) async {
    await _seedWorkoutWithExercises(firestore);
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    final reps = find.widgetWithText(TextField, 'Reps').first;
    final weight = find.widgetWithText(TextField, 'Weight (lb)').first;
    await tester.enterText(reps, '8');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    final saved = localStore.value!;
    await container.read(workoutCompletionDraftRepositoryProvider).save(
          WorkoutCompletionDraft.fromMap({
            ...saved.toMap(),
            'revision': saved.revision + 3,
            'clientId': 'other-tab',
            'slotInputs': {
              ...saved.slotInputs,
              'slot-pushup': {
                ...saved.slotInputs['slot-pushup']!,
                'setInputs': [
                  {'reps': '12', 'weight': '50'},
                ],
              },
            },
          }),
        );
    await tester.enterText(weight, '60');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(reps).controller!.text, '12');
    expect(tester.widget<TextField>(weight).controller!.text, '50');
    await tester.enterText(weight, '60');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(localStore.value!.slotInputs['slot-pushup']!['setInputs'][0]['reps'],
        '12');
  });

  testWidgets(
      'legacy aggregate drafts need explicit confirmation, even after reload',
      (tester) async {
    await _seedWorkoutWithExercises(firestore);
    localStore.value = WorkoutCompletionDraft(
      instanceId: 'instance-2',
      athleteId: 'athlete-1',
      rpe: 6,
      durationMinutes: 45,
      revision: 1,
      clientId: 'legacy-device',
      updatedAt: DateTime.utc(2026, 10, 4),
      sourceRoute: '/athlete/workouts/instance-2',
      slotInputs: const {
        'slot-pushup': {'sets': '3', 'reps': '8', 'weight': '50'}
      },
    );
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Reps'), findsOneWidget);
    expect(find.textContaining('Individual sets were not recorded'),
        findsOneWidget);
    expect(find.textContaining('Legacy aggregate'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(
        localStore.value!.slotInputs['slot-pushup']!['legacyAggregate'], true);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    expect(find.textContaining('Individual sets were not recorded'),
        findsOneWidget);
    final confirm = find.text('Confirm these recorded sets');
    await tester.ensureVisible(confirm);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(
        find.textContaining('Individual sets were not recorded'), findsNothing);
  });

  testWidgets('desktop keeps a continuous list with spaced exercises',
      (tester) async {
    await _seedWorkoutWithExercises(firestore);
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    expect(find.textContaining('Exercise 1 of'), findsNothing);
    expect(find.text('Next exercise'), findsNothing);
    final separator =
        find.byKey(const ValueKey('exercise-separator-slot-pushup'));
    final divider = tester.widget<Divider>(separator);
    expect(divider.height, 3);
    expect(divider.thickness, 3);
    expect(
        divider.color, Theme.of(tester.element(separator)).colorScheme.outline);
    expect(
        tester
            .widget<Padding>(
              find
                  .ancestor(of: separator, matching: find.byType(Padding))
                  .first,
            )
            .padding,
        const EdgeInsets.symmetric(vertical: 32));
  });

  testWidgets('recording title shows workout name and scheduled date',
      (tester) async {
    await pumpScreen(tester);
    await tester.pumpAndSettle();
    final title = find.byKey(WorkoutCompletionScreen.titleKey);
    expect(find.descendant(of: title, matching: find.text('Push workout')),
        findsOneWidget);
    expect(find.descendant(of: title, matching: find.text('2026-10-04')),
        findsOneWidget);
    expect(find.text('Complete Workout'), findsNothing);
    await tester.scrollUntilVisible(find.text('Mark as Completed'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Mark as Completed'), findsOneWidget);
  });

  testWidgets('missing template header does not block recording',
      (tester) async {
    await firestore.collection('workoutTemplates').doc('workout-1').delete();
    await pumpScreen(tester);
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byKey(WorkoutCompletionScreen.titleKey),
            matching: find.text('Workout')),
        findsOneWidget);
    await tester.scrollUntilVisible(find.text('Mark as Completed'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Mark as Completed'), findsOneWidget);
  });

  testWidgets(
      'timed actual survives card recycling instead of prescription reset',
      (tester) async {
    tester.view.physicalSize = const Size(800, 320);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _seedWorkoutWithExercises(firestore);
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    final list = find
        .descendant(
          of: find.byKey(WorkoutCompletionScreen.listKey),
          matching: find.byType(Scrollable),
        )
        .first;
    final duration = find.widgetWithText(TextField, 'Duration (seconds)');
    await tester.scrollUntilVisible(duration, 150, scrollable: list);
    await tester.enterText(duration, '35');
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Mark as Completed'), 250,
        scrollable: list);
    await tester.pumpAndSettle();
    expect(duration, findsNothing);
    await tester.scrollUntilVisible(duration, -150, scrollable: list);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(duration).controller!.text, '35');
  });

  testWidgets('shows unauthorized state for another athlete', (tester) async {
    container.dispose();
    container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith(
          (ref) => Stream.value(_FakeUser('athlete-2')),
        ),
        workoutInstanceRepositoryProvider.overrideWithValue(
          WorkoutInstanceRepository(firestore: firestore),
        ),
      ],
    );
    await container.read(authStateProvider.future);

    await pumpScreen(tester);
    await tester.pumpAndSettle();

    expect(find.text('Workout unavailable'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('autosaves and restores RPE, duration, and notes after reload',
      (tester) async {
    await pumpScreen(tester);
    await tester.pumpAndSettle();
    expect(find.text('Saved'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.add_circle_outline));
    await tester.enterText(find.byType(TextField), 'Recovered notes');
    final slider = tester.widget<Slider>(find.byType(Slider));
    slider.onChanged!(8);
    await tester.pump();
    expect(find.text('Saving...'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    expect(find.text('Saved'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await pumpScreen(tester);
    await tester.pumpAndSettle();

    expect(find.text('8'), findsOneWidget);
    expect(find.text('50 min'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      'Recovered notes',
    );
    expect(
      find.textContaining('Restored saved workout progress'),
      findsOneWidget,
    );
  });

  testWidgets('autosave refreshes the dashboard saved-draft signal',
      (tester) async {
    final signal = workoutHasSavedDraftProvider('instance-1');
    final subscription = container.listen(signal, (_, __) {});
    addTearDown(subscription.close);
    expect(await container.read(signal.future), isFalse);
    await pumpScreen(tester);
    await tester.pumpAndSettle();
    tester.widget<Slider>(find.byType(Slider)).onChanged!(8);
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    expect(await container.read(signal.future), isTrue);
  });

  testWidgets(
      'provider recreation retains active draft identity and genuine conflicts',
      (tester) async {
    container.dispose();
    var identityReads = 0;
    container = ProviderContainer(overrides: [
      authStateProvider
          .overrideWith((ref) => Stream.value(_FakeUser('athlete-1'))),
      workoutInstanceRepositoryProvider
          .overrideWithValue(WorkoutInstanceRepository(firestore: firestore)),
      workoutTemplateRepositoryProvider
          .overrideWithValue(WorkoutTemplateRepository(firestore: firestore)),
      workoutDraftLocalStoreProvider.overrideWithValue(localStore),
      workoutCompletionDraftRepositoryProvider.overrideWith((ref) =>
          WorkoutCompletionDraftRepository(
              firestore: firestore, localStore: localStore)),
      workoutDraftClientIdProvider.overrideWith(
          (ref) => identityReads++ == 0 ? 'original-tab' : 'replacement-tab'),
    ]);
    await container.read(authStateProvider.future);
    await pumpScreen(tester);
    await tester.pumpAndSettle();
    final state = tester.state(find.byType(WorkoutCompletionScreen));
    final originalRepo =
        container.read(workoutCompletionDraftRepositoryProvider);
    await tester.enterText(find.byType(TextField), 'First save');
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    expect(localStore.value!.revision, 1);
    await originalRepo.save(_draftForTest(
        revision: 2, clientId: 'original-tab', notes: 'Own newer save'));

    container.invalidate(workoutDraftClientIdProvider);
    container.invalidate(workoutCompletionDraftRepositoryProvider);
    expect(container.read(workoutDraftClientIdProvider), 'replacement-tab');
    expect(container.read(workoutCompletionDraftRepositoryProvider),
        isNot(same(originalRepo)));
    await tester.enterText(find.byType(TextField), 'Continue editing');
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(WorkoutCompletionScreen)), same(state));
    expect(find.text('Newer progress restored'), findsNothing);
    expect(find.text('Saved'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Latest continuation');
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    expect(localStore.value!.clientId, 'original-tab');
    expect(localStore.value!.revision, 3);
    expect(localStore.value!.athleteNotes, 'Latest continuation');

    await originalRepo.save(_draftForTest(
        revision: 8, clientId: 'genuine-other-tab', notes: 'Other tab latest'));
    await tester.enterText(find.byType(TextField), 'Stale contested edit');
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    expect(find.text('Newer progress restored'), findsOneWidget);
    expect(localStore.value!.clientId, 'genuine-other-tab');
    expect(localStore.value!.revision, 8);
    expect(localStore.value!.athleteNotes, 'Other tab latest');
  });

  testWidgets(
      'provider replacement during save retains writer and latest input',
      (tester) async {
    container.dispose();
    final gate = Completer<void>();
    final originalRepo = _DelayedFirstSaveRepository(
        firestore: firestore, localStore: localStore, gate: gate);
    var repositories = 0;
    var identities = 0;
    container = ProviderContainer(overrides: [
      authStateProvider
          .overrideWith((ref) => Stream.value(_FakeUser('athlete-1'))),
      workoutInstanceRepositoryProvider
          .overrideWithValue(WorkoutInstanceRepository(firestore: firestore)),
      workoutTemplateRepositoryProvider
          .overrideWithValue(WorkoutTemplateRepository(firestore: firestore)),
      workoutDraftLocalStoreProvider.overrideWithValue(localStore),
      workoutCompletionDraftRepositoryProvider.overrideWith((ref) =>
          repositories++ == 0
              ? originalRepo
              : WorkoutCompletionDraftRepository(
                  firestore: firestore, localStore: localStore)),
      workoutDraftClientIdProvider.overrideWith(
          (ref) => identities++ == 0 ? 'original-tab' : 'replacement-tab'),
    ]);
    await container.read(authStateProvider.future);
    await pumpScreen(tester);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'First pending save');
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    expect(localStore.value!.revision, 1);
    container.invalidate(workoutDraftClientIdProvider);
    container.invalidate(workoutCompletionDraftRepositoryProvider);
    await tester.enterText(find.byType(TextField), 'Latest input');
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    gate.complete();
    await tester.pumpAndSettle();
    expect(localStore.value!.clientId, 'original-tab');
    expect(localStore.value!.revision, 2);
    expect(localStore.value!.athleteNotes, 'Latest input');
    expect(find.text('Saved'), findsOneWidget);
  });

  testWidgets('account switch cannot overwrite loaded owner local draft',
      (tester) async {
    container.dispose();
    final auth = StreamController<User?>();
    addTearDown(auth.close);
    container = ProviderContainer(overrides: [
      authStateProvider.overrideWith((ref) => auth.stream),
      workoutInstanceRepositoryProvider
          .overrideWithValue(WorkoutInstanceRepository(firestore: firestore)),
      workoutTemplateRepositoryProvider
          .overrideWithValue(WorkoutTemplateRepository(firestore: firestore)),
      workoutDraftLocalStoreProvider.overrideWithValue(localStore),
      workoutCompletionDraftRepositoryProvider.overrideWithValue(
          WorkoutCompletionDraftRepository(
              firestore: firestore, localStore: localStore)),
      workoutDraftClientIdProvider.overrideWithValue('original-tab'),
    ]);
    final signedIn = container.read(authStateProvider.future);
    auth.add(_FakeUser('athlete-1'));
    await signedIn;
    await pumpScreen(tester);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Owner saved progress');
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    auth.add(_FakeUser('athlete-2'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Wrong account edit');
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    expect(localStore.value!.athleteId, 'athlete-1');
    expect(localStore.value!.athleteNotes, 'Owner saved progress');
    await tester.scrollUntilVisible(
      find.text('Mark as Completed'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Mark as Completed'));
    await tester.pumpAndSettle();
    expect(
        (await firestore.collection('workoutInstances').doc('instance-1').get())
            .data()!['status'],
        'scheduled');
    expect(localStore.value!.athleteId, 'athlete-1');
    auth.add(null);
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();
    expect(localStore.value!.revision, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('lifecycle save uses a web-safe generated client ID',
      (tester) async {
    container.dispose();
    final bounds = <int>[];
    container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith(
          (ref) => Stream.value(_FakeUser('athlete-1')),
        ),
        workoutInstanceRepositoryProvider.overrideWithValue(
          WorkoutInstanceRepository(firestore: firestore),
        ),
        workoutTemplateRepositoryProvider.overrideWithValue(
          WorkoutTemplateRepository(firestore: firestore),
        ),
        workoutDraftLocalStoreProvider.overrideWithValue(localStore),
        workoutCompletionDraftRepositoryProvider.overrideWithValue(
          WorkoutCompletionDraftRepository(
            firestore: firestore,
            localStore: localStore,
          ),
        ),
        workoutDraftClientIdGeneratorProvider.overrideWithValue(
          WorkoutDraftClientIdGenerator(
            clock: () => DateTime.utc(2026, 10, 4, 21, 10),
            randomInt: (max) {
              bounds.add(max);
              return bounds.length - 1;
            },
          ),
        ),
        workoutDraftClientIdStoreProvider.overrideWithValue(
          _MemoryClientIdStore(),
        ),
      ],
    );
    await container.read(authStateProvider.future);

    await pumpScreen(tester);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Lifecycle save');
    await tester.pump();
    expect(find.text('Saving...'), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pumpAndSettle();

    expect(find.text('Saved'), findsOneWidget);
    expect(localStore.value?.athleteNotes, 'Lifecycle save');
    expect(
      localStore.value?.clientId,
      endsWith('-000102030405060708090a0b0c0d0e0f'),
    );
    expect(bounds, everyElement(256));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('client ID storage failure shows retryable load failure',
      (tester) async {
    container.dispose();
    container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith(
          (ref) => Stream.value(_FakeUser('athlete-1')),
        ),
        workoutInstanceRepositoryProvider.overrideWithValue(
          WorkoutInstanceRepository(firestore: firestore),
        ),
        workoutTemplateRepositoryProvider.overrideWithValue(
          WorkoutTemplateRepository(firestore: firestore),
        ),
        workoutDraftLocalStoreProvider.overrideWithValue(localStore),
        workoutCompletionDraftRepositoryProvider.overrideWithValue(
          WorkoutCompletionDraftRepository(
            firestore: firestore,
            localStore: localStore,
          ),
        ),
        workoutDraftClientIdStoreProvider.overrideWithValue(
          _ThrowingClientIdStore(),
        ),
      ],
    );
    await container.read(authStateProvider.future);

    await pumpScreen(tester);
    await tester.pumpAndSettle();

    expect(find.text('Could not load workout'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Retry'), findsOneWidget);
    expect(find.textContaining('session storage unavailable'), findsNothing);
    expect(find.textContaining('Allow this site to save data'), findsOneWidget);
    expect(localStore.value, isNull);
  });

  testWidgets(
      'root recreation in one tab restores lifecycle save without conflict',
      (tester) async {
    container.dispose();
    final clientIdStore = _MemoryClientIdStore();
    final generator = WorkoutDraftClientIdGenerator(
      clock: () => DateTime.utc(2026, 10, 4, 21, 10),
      randomInt: (_) => 0xab,
    );

    ProviderContainer createContainer() {
      return ProviderContainer(
        overrides: [
          authStateProvider.overrideWith(
            (ref) => Stream.value(_FakeUser('athlete-1')),
          ),
          workoutInstanceRepositoryProvider.overrideWithValue(
            WorkoutInstanceRepository(firestore: firestore),
          ),
          workoutTemplateRepositoryProvider.overrideWithValue(
            WorkoutTemplateRepository(firestore: firestore),
          ),
          workoutDraftLocalStoreProvider.overrideWithValue(localStore),
          workoutCompletionDraftRepositoryProvider.overrideWithValue(
            WorkoutCompletionDraftRepository(
              firestore: firestore,
              localStore: localStore,
            ),
          ),
          workoutDraftClientIdStoreProvider.overrideWithValue(clientIdStore),
          workoutDraftClientIdGeneratorProvider.overrideWithValue(generator),
        ],
      );
    }

    container = createContainer();
    await container.read(authStateProvider.future);
    await pumpScreen(tester);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Lifecycle recreation');
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pumpAndSettle();
    final originalClientId = localStore.value?.clientId;
    expect(originalClientId, isNotNull);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    container.dispose();
    container = createContainer();
    await container.read(authStateProvider.future);
    await pumpScreen(tester);
    await tester.pumpAndSettle();

    expect(localStore.value?.clientId, originalClientId);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      'Lifecycle recreation',
    );
    expect(find.textContaining('another'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('newer same-tab lifecycle revision restores normally',
      (tester) async {
    final repository = WorkoutCompletionDraftRepository(
      firestore: firestore,
      localStore: localStore,
    );
    await repository.save(
      _draftForTest(
        revision: 2,
        clientId: 'test-tab',
        notes: 'Newest lifecycle notes',
      ),
    );
    localStore.value = _draftForTest(
      revision: 1,
      clientId: 'test-tab',
      notes: 'Older local snapshot',
    );

    await pumpScreen(tester);
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      'Newest lifecycle notes',
    );
    expect(find.text('Restored saved workout progress.'), findsOneWidget);
    expect(find.textContaining('another'), findsNothing);
  });

  testWidgets('newer different-tab revision retains conflict disclosure',
      (tester) async {
    final repository = WorkoutCompletionDraftRepository(
      firestore: firestore,
      localStore: localStore,
    );
    await repository.save(
      _draftForTest(
        revision: 2,
        clientId: 'other-tab',
        notes: 'Other tab notes',
      ),
    );
    localStore.value = _draftForTest(
      revision: 1,
      clientId: 'test-tab',
      notes: 'Current tab notes',
    );

    await pumpScreen(tester);
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      'Other tab notes',
    );
    expect(find.textContaining('another device or tab'), findsOneWidget);
  });

  testWidgets('renders a completed workout as immutable details',
      (tester) async {
    await firestore.collection('workoutInstances').doc('instance-1').update({
      'status': 'completed',
      'completedAt': DateTime.utc(2026, 10, 4, 13),
      'rpe': 9,
      'durationMinutes': 65,
      'athleteNotes': 'Done',
    });

    await pumpScreen(tester);
    await tester.pumpAndSettle();

    expect(find.byKey(WorkoutCompletionScreen.titleKey), findsOneWidget);
    expect(find.text('Push workout'), findsOneWidget);
    expect(find.text('Completion Details'), findsOneWidget);
    expect(find.textContaining('Duration: 65 min'), findsOneWidget);
    expect(find.text('Mark as Completed'), findsNothing);
  });

  testWidgets('direct-route completion returns to the athlete workspace',
      (tester) async {
    final router = GoRouter(
      initialLocation: '/athlete/workouts/instance-1',
      routes: [
        GoRoute(
          path: '/athlete/today',
          builder: (_, __) => const Scaffold(body: Text('Athlete Today')),
        ),
        GoRoute(
          path: '/athlete/workouts/:instanceId',
          builder: (_, state) => WorkoutCompletionScreen(
            instanceId: state.pathParameters['instanceId']!,
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Mark as Completed'),
      300,
      scrollable: find.byType(Scrollable).first,
    );

    expect(
      find.text('Mark as Completed'),
      findsOneWidget,
      reason: tester
          .widgetList<Text>(find.byType(Text))
          .map((widget) => widget.data)
          .whereType<String>()
          .join(' | '),
    );
    await tester.tap(find.text('Mark as Completed'));
    await tester.pumpAndSettle();

    expect(find.text('Athlete Today'), findsOneWidget);
    expect(
      (await firestore.collection('workoutInstances').doc('instance-1').get())
          .data()?['status'],
      'completed',
    );
    expect(localStore.value, isNull);
  });

  testWidgets(
      'completion expands and scrolls to invalid sets while raw drafts autosave',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await changeToCircuit(3, 3);
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    final reps = find.byKey(const ValueKey('set-reps-slot-pushup-0'));
    final weight = find.byKey(const ValueKey('set-weight-slot-pushup-0'));
    await tester.ensureVisible(reps);
    await tester.enterText(reps, '');
    await tester.enterText(weight, 'bad');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    final rows =
        localStore.value!.slotInputs['slot-pushup']!['setInputs'] as List;
    expect(rows.first, {'reps': '', 'weight': 'bad'});
    final collapse = find.descendant(
        of: find.byKey(const ValueKey('slot-pushup')),
        matching: find.byIcon(Icons.expand_less));
    await tester.ensureVisible(collapse);
    await tester.pumpAndSettle();
    await tester.tap(collapse);
    await tester.pumpAndSettle();
    expect(reps, findsNothing);
    await tester.scrollUntilVisible(find.text('Mark as Completed'), 300,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Mark as Completed'));
    await tester.pumpAndSettle();
    expect(reps.hitTestable(), findsOneWidget);
    expect(tester.widget<TextField>(reps).decoration!.errorText, 'Enter reps');
    expect(tester.widget<TextField>(weight).decoration!.errorText,
        'Use a whole number');
    expect(tester.widget<TextField>(reps).controller!.text, '');
    expect(
        (await firestore.collection('workoutInstances').doc('instance-2').get())
            .data()!['status'],
        'scheduled');
    final saved = localStore.value!;
    await container.read(workoutCompletionDraftRepositoryProvider).save(
          WorkoutCompletionDraft.fromMap({
            ...saved.toMap(),
            'revision': saved.revision + 3,
            'clientId': 'other-tab',
          }),
        );
    await tester.enterText(weight, '42');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(weight).controller!.text, 'bad');
    expect(tester.widget<TextField>(reps).decoration!.errorText, 'Enter reps');
    expect(tester.widget<TextField>(weight).decoration!.errorText,
        'Use a whole number');
    await tester.enterText(reps, '0');
    await tester.enterText(weight, '0');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(reps).decoration!.errorText, isNull);
    expect(tester.widget<TextField>(weight).decoration!.errorText, isNull);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(
        (localStore.value!.slotInputs['slot-pushup']!['setInputs'] as List)
            .first,
        {'reps': '0', 'weight': '0'});
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(reps).controller!.text, '0');
    expect(tester.widget<TextField>(weight).controller!.text, '0');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a late circuit field is revealed rather than just its card',
      (tester) async {
    await changeToCircuit(3, 3);
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    final weight = find.byKey(const ValueKey('set-weight-slot-pushup-8'));
    await tester.ensureVisible(weight);
    await tester.pumpAndSettle();
    await tester.enterText(weight, '-1');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.scrollUntilVisible(find.text('Mark as Completed'), 300,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Mark as Completed'));
    await tester.pumpAndSettle();
    expect(weight.hitTestable(), findsOneWidget);
    expect(tester.widget<TextField>(weight).decoration!.errorText,
        'Use 0 or more');
    expect(find.text('Check highlighted fields.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets(
      'standard exercise card shows media/instructions by default, '
      'collapses, and records sets/reps/weight actuals', (tester) async {
    await _seedWorkoutWithExercises(firestore);

    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();

    final pushupCard = find.byKey(const ValueKey('slot-pushup'));
    final instructionsInPushupCard = find.descendant(
      of: pushupCard,
      matching: find.text('Instructions'),
    );
    final setsFieldInPushupCard = find.descendant(
      of: pushupCard,
      matching: find.text('Add set'),
    );

    expect(find.text('Push Up'), findsOneWidget);
    expect(find.textContaining('A basic push up.'), findsOneWidget);
    expect(find.byType(BoundedScrollableText), findsWidgets);
    expect(setsFieldInPushupCard, findsOneWidget);
    expect(find.widgetWithText(TextField, 'Reps'), findsNWidgets(3));
    expect(find.widgetWithText(TextField, 'Weight (lb)'), findsNWidgets(3));

    expect(instructionsInPushupCard, findsOneWidget);
    await tester.tap(find.byIcon(Icons.expand_less).first);
    await tester.pumpAndSettle();
    expect(instructionsInPushupCard, findsNothing);
    expect(setsFieldInPushupCard, findsNothing);

    await tester.tap(find.byIcon(Icons.expand_more).first);
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextField, 'Reps').first, '12');
    await tester.enterText(
        find.widgetWithText(TextField, 'Weight (lb)').first, '60');
    await tester.ensureVisible(find.byTooltip('Remove set 3'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Remove set 3'));
    await tester.pump();
    await tester.ensureVisible(find.text('Add set'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add set'));
    await tester.pump();
    await tester.enterText(find.widgetWithText(TextField, 'Reps').last, '0');
    await tester.enterText(
        find.widgetWithText(TextField, 'Weight (lb)').last, '65');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();

    await tester.scrollUntilVisible(
      find.text('Mark as Completed'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Mark as Completed'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mark as Completed'));
    await tester.pumpAndSettle();

    final results = await firestore
        .collection('workoutInstances')
        .doc('instance-2')
        .collection('slotResults')
        .doc('slot-pushup')
        .get();
    expect(results.data()?['setResults'], '12:60|10:0|0:65');
    expect(results.data()?['reps'], isNull);
    expect(results.data()?['weight'], isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    expect(find.textContaining('Set 3: 0 reps / 65 lb'), findsOneWidget);
    expect(find.text('Add set'), findsNothing);
  });

  testWidgets(
      'climbing route card shows attempts/sent inputs and records actuals',
      (tester) async {
    await _seedWorkoutWithExercises(firestore);

    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('Boulder Problem'),
      300,
      scrollable: find.byType(Scrollable).first,
    );

    expect(find.text('Boulder Problem'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Attempts'), findsOneWidget);
    expect(find.text('Sent the route'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Attempts'), '5');
    await tester.tap(find.text('Sent the route'));
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();

    await tester.scrollUntilVisible(
      find.text('Mark as Completed'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Mark as Completed'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mark as Completed'));
    await tester.pumpAndSettle();

    final results = await firestore
        .collection('workoutInstances')
        .doc('instance-2')
        .collection('slotResults')
        .doc('slot-boulder')
        .get();
    expect(results.data()?['attempts'], 5);
    expect(results.data()?['sent'], true);
  });

  testWidgets('timer override survives collapsed and offscreen exercise cards',
      (tester) async {
    await _seedWorkoutWithExercises(firestore);
    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Plank Hold'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    final timer = find.byKey(const ValueKey('work-timer-slot-plank'));
    await tester.ensureVisible(timer);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
      of: timer,
      matching: find.byTooltip('Change work timer duration'),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Duration (seconds)'),
      '45',
    );
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Plank Hold'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Plank Hold'));
    await tester.pumpAndSettle();
    expect(timer, findsNothing);
    await tester.tap(find.text('Plank Hold'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: timer, matching: find.text('0:45')),
      findsOneWidget,
    );
    final state = tester.state<WorkoutTimerWidgetState>(timer);
    await tester.scrollUntilVisible(
      find.text('Mark as Completed'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.scrollUntilVisible(
      find.text('Plank Hold'),
      -300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.state<WorkoutTimerWidgetState>(timer), same(state));
    expect(
      find.descendant(of: timer, matching: find.text('0:45')),
      findsOneWidget,
    );
  });

  testWidgets(
      'timed exercise work timer counts down and fills in duration; rest '
      'timer records restSeconds', (tester) async {
    await _seedWorkoutWithExercises(firestore);

    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('Plank Hold'),
      300,
      scrollable: find.byType(Scrollable).first,
    );

    final workTimer = find.byKey(const ValueKey('work-timer-slot-plank'));
    final restTimer = find.byKey(const ValueKey('rest-timer-slot-plank'));
    expect(workTimer, findsOneWidget);
    expect(restTimer, findsOneWidget);
    expect(
      find.descendant(of: workTimer, matching: find.text('0:30')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: restTimer, matching: find.text('0:15')),
      findsOneWidget,
    );

    // Starting the work timer ticks down and fills in the duration field.
    final workTimerState = tester.state<WorkoutTimerWidgetState>(workTimer);
    workTimerState.now = tester.binding.clock.now;
    workTimerState.start();
    await tester.pump(const Duration(seconds: 3));
    expect(
      find.descendant(of: workTimer, matching: find.text('0:27')),
      findsOneWidget,
    );
    expect(
      find.widgetWithText(TextField, 'Duration (seconds)'),
      findsOneWidget,
    );
    final durationField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Duration (seconds)'),
    );
    expect(durationField.controller?.text, '3');

    // Pausing stops the countdown.
    workTimerState.pause();
    await tester.pump(const Duration(seconds: 3));
    expect(
      find.descendant(of: workTimer, matching: find.text('0:27')),
      findsOneWidget,
    );

    // Starting the rest timer records the elapsed restSeconds onto the
    // actual once the workout is completed.
    final restTimerState = tester.state<WorkoutTimerWidgetState>(restTimer);
    restTimerState.now = tester.binding.clock.now;
    restTimerState.start();
    await tester.pump(const Duration(seconds: 5));
    restTimerState.pause();
    await tester.pump();

    await tester.scrollUntilVisible(
      find.text('Mark as Completed'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Mark as Completed'));
    await tester.pumpAndSettle();

    final results = await firestore
        .collection('workoutInstances')
        .doc('instance-2')
        .collection('slotResults')
        .doc('slot-plank')
        .get();
    expect(results.data()?['durationSeconds'], 3);
    expect(results.data()?['restSeconds'], 5);
  });

  testWidgets(
      'AMRAP card shows a time-cap countdown and records roundsCompleted',
      (tester) async {
    await _seedWorkoutWithExercises(firestore);

    await pumpScreen(tester, id: 'instance-2');
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('Burpee Round'),
      300,
      scrollable: find.byType(Scrollable).first,
    );

    final capTimer = find.byKey(const ValueKey('amrap-timer-slot-amrap'));
    expect(capTimer, findsOneWidget);
    expect(
      find.descendant(of: capTimer, matching: find.text('0:20')),
      findsOneWidget,
    );

    final roundsField = find.widgetWithText(TextField, 'Rounds completed');
    expect(roundsField, findsOneWidget);
    await tester.enterText(roundsField, '7');
    await tester.pump();

    await tester.scrollUntilVisible(
      find.text('Mark as Completed'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Mark as Completed'));
    await tester.pumpAndSettle();

    final results2 = await firestore
        .collection('workoutInstances')
        .doc('instance-2')
        .collection('slotResults')
        .doc('slot-amrap')
        .get();
    expect(results2.data()?['roundsCompleted'], 7);
    expect(results2.data()?['sets'], isNull);
    expect(results2.data()?['durationSeconds'], isNull);
  });
}

WorkoutCompletionDraft _draftForTest({
  required int revision,
  required String clientId,
  required String notes,
}) {
  return WorkoutCompletionDraft(
    instanceId: 'instance-1',
    athleteId: 'athlete-1',
    rpe: 6,
    durationMinutes: 45,
    athleteNotes: notes,
    revision: revision,
    clientId: clientId,
    updatedAt: DateTime.utc(2026, 10, 4, 12, revision),
    sourceRoute: '/athlete/workouts/instance-1',
  );
}

Future<void> _seedWorkout(FakeFirebaseFirestore firestore) async {
  final now = DateTime.utc(2026, 10, 4, 12);
  await firestore.collection('workoutTemplates').doc('workout-1').set({
    'name': 'Push workout',
    'ownerId': 'trainer-1',
    'createdBy': 'trainer-1',
    'currentVersion': 1,
    'workoutType': 'push',
  });
  await firestore.collection('workoutInstances').doc('instance-1').set({
    'programId': 'program-1',
    'athleteId': 'athlete-1',
    'workoutTemplateId': 'workout-1',
    'workoutTemplateVersion': 1,
    'scheduledDate': '2026-10-04',
    'assignedBy': 'trainer-1',
    'assignedAt': now,
    'status': 'scheduled',
    'workoutType': 'push',
    'createdAt': now,
    'updatedAt': now,
  });
  await firestore
      .collection('workoutTemplates')
      .doc('workout-1')
      .collection('workoutTemplateVersions')
      .doc('1')
      .set({
    'versionNumber': 1,
    'publishedAt': now,
    'exercises': <Map<String, dynamic>>[],
  });
}

/// Seeds a second workout instance with a standard exercise block and a
/// climbing route block (each backed by a published exercise template),
/// used by tests exercising the exercise-card media/instructions and
/// mode-aware actual-recording UI.
Future<void> _seedWorkoutWithExercises(FakeFirebaseFirestore firestore) async {
  final now = DateTime.utc(2026, 10, 4, 12);
  await firestore.collection('workoutTemplates').doc('workout-2').set({
    'name': 'Mixed workout',
    'ownerId': 'trainer-1',
    'createdBy': 'trainer-1',
    'currentVersion': 1,
    'workoutType': 'push',
  });
  await firestore.collection('workoutInstances').doc('instance-2').set({
    'programId': 'program-1',
    'athleteId': 'athlete-1',
    'workoutTemplateId': 'workout-2',
    'workoutTemplateVersion': 1,
    'scheduledDate': '2026-10-04',
    'assignedBy': 'trainer-1',
    'assignedAt': now,
    'status': 'scheduled',
    'workoutType': 'push',
    'createdAt': now,
    'updatedAt': now,
  });
  await firestore
      .collection('workoutTemplates')
      .doc('workout-2')
      .collection('workoutTemplateVersions')
      .doc('1')
      .set({
    'versionNumber': 1,
    'publishedAt': now,
    'storageFormat': 'typedWorkoutBlocksV1',
    'blocks': [
      {
        'blockId': 'block-pushup',
        'type': 'standardExercise',
        'sortOrder': 0,
        'slotIds': ['slot-pushup'],
        'slotStartOrder': 0,
        'slotCount': 1,
      },
      {
        'blockId': 'block-boulder',
        'type': 'climbingRoute',
        'sortOrder': 1,
        'slotIds': ['slot-boulder'],
        'slotStartOrder': 1,
        'slotCount': 1,
        'grade': 'V4',
        'color': 'Blue',
        'targetAttempts': 3,
      },
      {
        'blockId': 'block-plank',
        'type': 'timedInterval',
        'sortOrder': 2,
        'slotIds': ['slot-plank'],
        'slotStartOrder': 2,
        'slotCount': 1,
        'rounds': 1,
        'workSeconds': 30,
        'restSeconds': 15,
      },
      {
        'blockId': 'block-amrap',
        'type': 'amrap',
        'sortOrder': 3,
        'slotIds': ['slot-amrap'],
        'slotStartOrder': 3,
        'slotCount': 1,
        'timeCapSeconds': 20,
      },
    ],
    'slots': [
      {
        'slotId': 'slot-pushup',
        'blockId': 'block-pushup',
        'exerciseId': 'ex-pushup',
        'exerciseVersion': 1,
        'sortOrder': 0,
        'exerciseName': 'Push Up',
        'prescription': {'mode': 'reps', 'sets': 3, 'reps': 10, 'weight': 0},
      },
      {
        'slotId': 'slot-boulder',
        'blockId': 'block-boulder',
        'exerciseId': 'ex-boulder',
        'exerciseVersion': 1,
        'sortOrder': 0,
        'exerciseName': 'Boulder Problem',
        'prescription': {'mode': 'reps'},
      },
      {
        'slotId': 'slot-plank',
        'blockId': 'block-plank',
        'exerciseId': 'ex-plank',
        'exerciseVersion': 1,
        'sortOrder': 0,
        'exerciseName': 'Plank Hold',
        'prescription': {'mode': 'time'},
      },
      {
        'slotId': 'slot-amrap',
        'blockId': 'block-amrap',
        'exerciseId': 'ex-burpee',
        'exerciseVersion': 1,
        'sortOrder': 0,
        'exerciseName': 'Burpee Round',
        'prescription': {'mode': 'amrap'},
      },
    ],
  });
  await firestore.collection('exerciseTemplates').doc('ex-pushup').set({
    'currentVersion': 1,
    'createdBy': 'trainer-1',
    'ownerId': 'trainer-1',
  });
  await firestore
      .collection('exerciseTemplates')
      .doc('ex-pushup')
      .collection('exerciseVersions')
      .doc('1')
      .set({
    'versionNumber': 1,
    'name': 'Push Up',
    'description': 'A basic push up.',
    'instructions':
        'Line one\nLine two\nLine three\nLine four\nLine five overflow',
    'publishedAt': now,
    'publishedBy': 'trainer-1',
  });
  await firestore.collection('exerciseTemplates').doc('ex-boulder').set({
    'currentVersion': 1,
    'createdBy': 'trainer-1',
    'ownerId': 'trainer-1',
  });
  await firestore
      .collection('exerciseTemplates')
      .doc('ex-boulder')
      .collection('exerciseVersions')
      .doc('1')
      .set({
    'versionNumber': 1,
    'name': 'Boulder Problem',
    'description': 'A bouldering problem on the wall.',
    'instructions': 'Climb the marked route to the top.',
    'publishedAt': now,
    'publishedBy': 'trainer-1',
  });
  await firestore.collection('exerciseTemplates').doc('ex-plank').set({
    'currentVersion': 1,
    'createdBy': 'trainer-1',
    'ownerId': 'trainer-1',
  });
  await firestore
      .collection('exerciseTemplates')
      .doc('ex-plank')
      .collection('exerciseVersions')
      .doc('1')
      .set({
    'versionNumber': 1,
    'name': 'Plank Hold',
    'description': 'Hold a plank position.',
    'instructions': 'Keep the body straight.',
    'publishedAt': now,
    'publishedBy': 'trainer-1',
  });
  await firestore.collection('exerciseTemplates').doc('ex-burpee').set({
    'currentVersion': 1,
    'createdBy': 'trainer-1',
    'ownerId': 'trainer-1',
  });
  await firestore
      .collection('exerciseTemplates')
      .doc('ex-burpee')
      .collection('exerciseVersions')
      .doc('1')
      .set({
    'versionNumber': 1,
    'name': 'Burpee Round',
    'description': 'As many burpee rounds as possible.',
    'instructions': 'Complete as many rounds as possible before time runs out.',
    'publishedAt': now,
    'publishedBy': 'trainer-1',
  });
}

class _DelayedFirstSaveRepository extends WorkoutCompletionDraftRepository {
  _DelayedFirstSaveRepository({
    required super.firestore,
    required super.localStore,
    required this.gate,
  });

  final Completer<void> gate;
  var saves = 0;

  @override
  Future<WorkoutDraftSaveResult> save(WorkoutCompletionDraft draft) async {
    final first = saves++ == 0;
    final result = await super.save(draft);
    if (first) await gate.future;
    return result;
  }
}

class _FakeUser extends Fake implements User {
  _FakeUser(this._uid);

  final String _uid;

  @override
  String get uid => _uid;
}

class _MemoryDraftStore implements WorkoutDraftLocalStore {
  WorkoutCompletionDraft? value;

  @override
  Future<void> delete(String instanceId, {int? throughEpoch}) async {
    if (throughEpoch == null || (value?.draftEpoch ?? 0) <= throughEpoch) {
      value = null;
    }
  }

  @override
  Future<WorkoutCompletionDraft?> read(String instanceId) async => value;

  @override
  Future<void> write(WorkoutCompletionDraft draft) async {
    value = draft;
  }
}

class _MemoryClientIdStore implements WorkoutDraftClientIdStore {
  String? value;

  @override
  String? read() => value;

  @override
  void write(String clientId) {
    value = clientId;
  }
}

class _ThrowingClientIdStore implements WorkoutDraftClientIdStore {
  @override
  String? read() => throw StateError('session storage unavailable');

  @override
  void write(String clientId) =>
      throw StateError('session storage unavailable');
}
