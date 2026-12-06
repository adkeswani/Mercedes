import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:stage5/core/enums.dart';
import 'package:stage5/features/profile/presentation/feedback_dialog.dart';

void main() {
  for (final error in [
    StateError('private-schema technical failure'),
    FirebaseException(
        plugin: 'cloud_firestore',
        code: 'unknown',
        message: 'private-schema document path'),
  ]) {
    testWidgets('keeps feedback and retry available after ${error.runtimeType}',
        (tester) async {
      var attempts = 0;
      await tester.pumpWidget(MaterialApp(
        home: FeedbackDialog(onSubmit: (_, __) async {
          attempts++;
          throw error;
        }),
      ));
      await tester.enterText(find.byType(TextFormField), 'Useful feedback');
      await tester.tap(find.widgetWithText(FilledButton, 'Send'));
      await tester.pumpAndSettle();
      expect(find.text('Unable to send feedback. Please try again.'),
          findsOneWidget);
      expect(find.textContaining('private-schema'), findsNothing);
      expect(find.text('Useful feedback'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.widgetWithText(FilledButton, 'Send'));
      await tester.pumpAndSettle();
      expect(attempts, 2);
    });
  }

  testWidgets('submits selected feedback and closes', (tester) async {
    FeedbackType? submittedType;
    String? submittedBody;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<bool>(
              context: context,
              builder: (_) => FeedbackDialog(
                onSubmit: (type, body) async {
                  submittedType = type;
                  submittedBody = body;
                },
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextFormField),
      '  The calendar is easy to use.  ',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await tester.pumpAndSettle();

    expect(submittedType, FeedbackType.general);
    expect(submittedBody, 'The calendar is easy to use.');
    expect(find.text('Send feedback'), findsNothing);
  });

  testWidgets('requires a feedback message', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: FeedbackDialog(onSubmit: (_, __) async {}),
      ),
    );

    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await tester.pump();

    expect(find.text('Enter your feedback'), findsOneWidget);
  });
}
