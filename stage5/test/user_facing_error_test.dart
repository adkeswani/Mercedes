import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stage5/core/enums.dart';
import 'package:stage5/core/user_facing_error.dart';

void main() {
  test('workout labels use readable words instead of enum identifiers', () {
    expect(WorkoutType.powerEndurance.label, 'Power Endurance');
    expect(WorkoutType.fullBody.label, 'Full Body');
  });

  const fallback = 'Could not save the workout. Please try again.';

  test('unknown errors never expose diagnostic details or backend messages',
      () {
    for (final error in [
      StateError('legacy-slot-private-id schema mismatch'),
      const FormatException('invalid snapshot storageFormat'),
      ArgumentError('pinned version 42 belongs to owner-private-id'),
      FirebaseException(
          plugin: 'cloud_firestore',
          code: 'unknown',
          message: 'private/document/path index required'),
    ]) {
      expect(userFacingError(error, fallback: fallback), fallback);
    }
  });

  test('known service errors provide safe, actionable recovery', () {
    for (final entry in {
      'permission-denied': 'using the right account',
      'unauthenticated': 'Sign in again',
      'network-request-failed': 'Check your connection',
      'unavailable': 'Check your connection',
      'deadline-exceeded': 'Check your connection',
      'resource-exhausted': 'try again later',
      'invalid-credential': 'Check your sign-in details',
      'popup-blocked': 'Allow pop-ups',
      'popup-closed-by-user': 'Sign-in was cancelled',
    }.entries) {
      final message = userFacingError(
          FirebaseException(
              plugin: 'test',
              code: entry.key,
              message: 'private-slot technical diagnostics'),
          fallback: fallback);
      expect(message, contains(entry.value));
      expect(message, isNot(contains('private-slot')));
      expect(message, isNot(contains(entry.key)));
    }
  });
}
