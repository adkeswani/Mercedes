import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:stage5/core/enums.dart';
import 'package:stage5/features/auth/data/user_profile_repository.dart';
import 'package:stage5/features/auth/domain/user_profile.dart';
import 'package:stage5/features/auth/presentation/app_entry_providers.dart';
import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/programs/domain/enrollment.dart';
import 'package:stage5/features/programs/presentation/enrollment_providers.dart';
import 'package:stage5/features/programs/presentation/program_providers.dart';
import 'package:stage5/features/relationships/domain/trainer_client_relationship.dart';
import 'package:stage5/features/relationships/presentation/trainer_client_relationship_providers.dart';
import 'package:stage5/features/workouts/presentation/schedule_assignment_screen.dart';
import 'package:stage5/features/workouts/presentation/trainer_calendar_screen.dart';
import 'package:stage5/features/workouts/presentation/workout_instance_providers.dart';
import 'package:stage5/features/workouts/presentation/workout_providers.dart';

const _athleteId = 'raw-athlete-uid-9f28a41';

void main() {
  final now = DateTime.utc(2026);
  final enrollment = Enrollment(
    id: 'enrollment',
    programId: 'program',
    athleteId: _athleteId,
    addedAt: now,
    addedBy: 'trainer',
    status: EnrollmentStatus.active,
    createdAt: now,
    createdBy: 'trainer',
    updatedAt: now,
    updatedBy: 'trainer',
  );
  final relationship = TrainerClientRelationship(
    id: 'relationship',
    trainerId: 'trainer',
    athleteId: _athleteId,
    status: TrainerClientRelationshipStatus.active,
    startedAt: now,
    createdAt: now,
    createdBy: 'trainer',
    updatedAt: now,
    updatedBy: 'trainer',
  );

  for (final surface in ['fixed assignment', 'assignment picker', 'calendar']) {
    for (final missingProfile in [true, false]) {
      testWidgets(
          '$surface hides UID while loading and missing=$missingProfile',
          (tester) async {
        final profiles = _Profiles();
        final calendarAthleteIds = <String>[];
        final fixed = surface == 'fixed assignment';
        final calendar = surface == 'calendar';
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              authStateProvider.overrideWith((ref) => Stream.value(null)),
              userProfileRepositoryProvider.overrideWithValue(profiles),
              programsProvider.overrideWith((ref) => Stream.value([])),
              programFoldersProvider.overrideWith((ref) => Stream.value([])),
              ownerEnrollmentsProvider
                  .overrideWith((ref) => Stream.value([enrollment])),
              trainerClientsProvider
                  .overrideWith((ref) => Stream.value([relationship])),
              workoutTemplatesProvider.overrideWith((ref) => Stream.value([])),
              athleteCalendarProvider.overrideWith((ref, range) {
                calendarAthleteIds.add(range.athleteId);
                return Stream.value([]);
              }),
            ],
            child: MaterialApp(
              home: calendar
                  ? const TrainerCalendarScreen(athleteId: _athleteId)
                  : ScheduleAssignmentScreen(
                      preselectedAthleteId: fixed ? _athleteId : null,
                    ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining(_athleteId), findsNothing);
        expect(profiles.reads, [_athleteId]);

        final picker = find.byType(DropdownButtonFormField<String>);
        final dropdown = find.descendant(
          of: picker,
          matching: find.byType(DropdownButton<String>),
        );
        if (!fixed) {
          final field = tester.widget<DropdownButton<String>>(dropdown);
          expect(field.items!.single.value, _athleteId);
          if (!calendar) {
            await tester.tap(picker);
            await tester.pumpAndSettle();
            expect(find.textContaining(_athleteId), findsNothing);
            expect(find.text('Loading athlete…'), findsWidgets);
            await tester.tap(find.text('Loading athlete…').last);
            await tester.pumpAndSettle();
          }
          expect(
            tester.state<FormFieldState<String>>(picker).value,
            _athleteId,
          );
        }
        expect(find.text('Loading athlete…'), findsWidgets);
        if (calendar) {
          expect(calendarAthleteIds, [_athleteId]);
        }

        profiles.result.complete(
          missingProfile
              ? null
              : UserProfile(
                  uid: _athleteId,
                  displayName: 'Alex Athlete',
                  email: 'alex@example.test',
                  createdAt: now,
                  createdBy: _athleteId,
                  updatedAt: now,
                  updatedBy: _athleteId,
                ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining(_athleteId), findsNothing);
        expect(find.text('Loading athlete…'), findsNothing);
        expect(
          find.text(missingProfile ? 'Athlete unavailable' : 'Alex Athlete'),
          findsWidgets,
        );
        expect(profiles.reads, [_athleteId]);
        if (!fixed) {
          expect(
            tester.state<FormFieldState<String>>(picker).value,
            _athleteId,
          );
          expect(
            tester.widget<DropdownButton<String>>(dropdown).items!.single.value,
            _athleteId,
          );
        }
        if (calendar) {
          expect(calendarAthleteIds, [_athleteId]);
        }
        expect(tester.takeException(), isNull);
      });
    }
  }
}

class _Profiles extends Fake implements UserProfileRepository {
  final reads = <String>[];
  final result = Completer<UserProfile?>();

  @override
  Future<UserProfile?> getUserProfile(String uid) {
    reads.add(uid);
    return result.future;
  }
}
