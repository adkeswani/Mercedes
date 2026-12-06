import 'dart:developer' as developer;

import 'package:firebase_core/firebase_core.dart';

/// Keeps diagnostic details in logs, never in user-visible error messages.
String userFacingError(
  Object error, {
  required String fallback,
  StackTrace? stackTrace,
}) {
  developer.log(
    fallback,
    name: 'stage5.ui',
    error: error,
    stackTrace: stackTrace,
  );
  if (error is FirebaseException) {
    return switch (error.code) {
      'permission-denied' =>
        'You do not have access to do this. Check that you are using the right account.',
      'unauthenticated' ||
      'user-token-expired' ||
      'invalid-user-token' =>
        'Your sign-in has expired. Sign in again and try again.',
      'network-request-failed' ||
      'unavailable' ||
      'deadline-exceeded' =>
        'Could not connect. Check your connection and try again.',
      'resource-exhausted' ||
      'too-many-requests' =>
        'Too many requests right now. Please try again later.',
      'invalid-credential' ||
      'wrong-password' ||
      'user-not-found' =>
        'Could not sign in. Check your sign-in details and try again.',
      'user-disabled' => 'This account is disabled. Contact support for help.',
      'popup-closed-by-user' ||
      'cancelled-popup-request' =>
        'Sign-in was cancelled. Try again when you are ready.',
      'popup-blocked' =>
        'Your browser blocked the sign-in window. Allow pop-ups and try again.',
      'account-exists-with-different-credential' =>
        'Use the sign-in method you previously used for this account.',
      _ => fallback,
    };
  }
  return fallback;
}
