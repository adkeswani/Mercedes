import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stage5/features/progress/data/spider_profile_repository.dart';
import 'package:stage5/features/progress/presentation/spider_profile_chart.dart';
import 'package:stage5/features/progress/presentation/spider_profile_providers.dart';
import 'package:stage5/features/progress/presentation/spider_profiles_screen.dart';

void main() {
  for (final width in [390.0, 1200.0]) {
    testWidgets(
        'explicit create, validation, cancel, axes and save at width $width',
        (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = SpiderProfileRepository(
        userId: 'athlete',
        firestore: FakeFirebaseFirestore(),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            spiderProfileRepositoryProvider.overrideWithValue(repository),
          ],
          child: const MaterialApp(home: SpiderProfilesScreen()),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Key key) async {
        final target = find.byKey(key);
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      Future<void> enter(Key key, String value) async {
        await tester.ensureVisible(find.byKey(key));
        await tester.enterText(find.byKey(key), value);
        await tester.pumpAndSettle();
      }

      await tap(const Key('spider-profile-add'));
      await enter(const Key('spider-profile-name'), 'Climbing');
      for (var i = 0; i < 3; i++) {
        await enter(
          Key('spider-axis-name-$i'),
          ['Strength', 'Technique', 'Endurance'][i],
        );
        await enter(Key('spider-axis-value-$i'), ['2.5', '0', '-1'][i]);
      }
      expect(await repository.watchAll().first, isEmpty);
      await tap(const Key('spider-profile-save'));
      expect(find.text('Use 0 or more'), findsOneWidget);
      await enter(const Key('spider-axis-value-2'), '');
      await tap(const Key('spider-profile-save'));
      expect(find.text('Enter a number'), findsOneWidget);
      await enter(const Key('spider-axis-value-2'), '21');
      await tap(const Key('spider-profile-save'));
      expect(find.byType(SpiderProfileEditor), findsNothing);
      expect(find.text('Scale: 0 to 50'), findsOneWidget);
      final saved = (await repository.watchAll().first).single;
      expect(find.byType(SpiderProfileChart), findsOneWidget);
      await tap(Key('spider-edit-${saved.id}'));
      await enter(const Key('spider-axis-value-0'), '101');
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect((await repository.watchAll().first).single.axes.first.value, 2.5);
      await tap(Key('spider-edit-${saved.id}'));
      await tap(const Key('spider-add-axis'));
      await enter(const Key('spider-axis-name-3'), 'Mobility');
      await enter(const Key('spider-axis-value-3'), '100.5');
      await tap(const Key('spider-profile-save'));
      expect(find.text('Scale: 0 to 200'), findsOneWidget);
      await tap(Key('spider-edit-${saved.id}'));
      await tap(const Key('spider-remove-axis-3'));
      await tap(const Key('spider-profile-save'));
      expect((await repository.watchAll().first).single.axes.length, 3);
      await tap(Key('spider-delete-${saved.id}'));
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(await repository.watchAll().first, hasLength(1));
      await tap(Key('spider-delete-${saved.id}'));
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(await repository.watchAll().first, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }
}
