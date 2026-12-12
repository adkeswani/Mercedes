import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:stage5/app.dart';
import 'package:stage5/core/browser_smoke_config.dart';
import 'package:stage5/core/routing/router.dart';
import 'package:stage5/core/web_workspace/pending_web_workspace_route.dart';
import 'package:stage5/core/web_workspace/web_workspace_mode.dart';
import 'package:stage5/core/web_workspace/web_workspace_preference.dart';
import 'package:stage5/features/auth/data/auth_repository.dart';
import 'package:stage5/features/auth/data/user_profile_repository.dart';
import 'package:stage5/features/auth/presentation/app_entry_providers.dart';
import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/auth/presentation/home_screen.dart';
import 'package:stage5/features/auth/presentation/web_workspace_shell.dart';
import 'package:stage5/features/exercises/presentation/exercise_list_screen.dart';
import 'package:stage5/features/exercises/presentation/exercise_providers.dart';
import 'package:stage5/features/profile/presentation/feedback_providers.dart';
import 'package:stage5/features/progress/presentation/climbing_progress_screen.dart';
import 'package:stage5/features/progress/presentation/progress_hub_screen.dart';
import 'package:stage5/features/progress/presentation/rpe_progress_screen.dart';
import 'package:stage5/features/programs/data/program_repository.dart';
import 'package:stage5/features/programs/presentation/athlete_program_instance_providers.dart';
import 'package:stage5/features/programs/presentation/athlete_programs_screen.dart';
import 'package:stage5/features/programs/presentation/enrollment_providers.dart';
import 'package:stage5/features/programs/presentation/program_list_screen.dart';
import 'package:stage5/features/programs/presentation/program_providers.dart';
import 'package:stage5/features/relationships/presentation/trainer_client_relationship_providers.dart';
import 'package:stage5/features/relationships/presentation/trainer_client_workspace_screen.dart';
import 'package:stage5/features/trainer_dashboard/domain/trainer_activity_event.dart';
import 'package:stage5/features/trainer_dashboard/presentation/trainer_dashboard_providers.dart';
import 'package:stage5/features/trainer_dashboard/presentation/trainer_dashboard_screen.dart';
import 'package:stage5/features/workouts/data/workout_instance_repository.dart';
import 'package:stage5/features/workouts/presentation/athlete_workout_history_screen.dart';
import 'package:stage5/features/workouts/presentation/calendar_screen.dart';
import 'package:stage5/features/workouts/presentation/trainer_calendar_screen.dart';
import 'package:stage5/features/workouts/presentation/workout_instance_providers.dart';
import 'package:stage5/features/workouts/presentation/workout_list_screen.dart';
import 'package:stage5/features/workouts/presentation/workout_providers.dart';

final _testAppEntryStateProvider =
    StateProvider<AppEntryState>((ref) => AppEntryState.signedOut);

void main() {
  group('WebWorkspaceModeController', () {
    test('defaults to athlete when no preference exists', () {
      final preference = _FakeWebWorkspacePreference();
      final controller = WebWorkspaceModeController(preference);

      expect(controller.state, WebWorkspaceMode.athlete);
      expect(preference.writes, isEmpty);
    });

    test('restores a valid saved mode', () {
      final controller = WebWorkspaceModeController(
        _FakeWebWorkspacePreference('trainer'),
      );

      expect(controller.state, WebWorkspaceMode.trainer);
    });

    test('ignores an unknown saved value', () {
      final controller = WebWorkspaceModeController(
        _FakeWebWorkspacePreference('administrator'),
      );

      expect(controller.state, WebWorkspaceMode.athlete);
    });

    test('persists a changed mode without changing identity state', () {
      final preference = _FakeWebWorkspacePreference();
      final controller = WebWorkspaceModeController(preference);

      controller.select(WebWorkspaceMode.trainer);

      expect(controller.state, WebWorkspaceMode.trainer);
      expect(preference.writes, ['trainer']);
    });
  });

  group('PendingWebWorkspaceRoute', () {
    test('retains a namespaced deep link through authentication', () {
      final pendingRoute = PendingWebWorkspaceRoute(
        '/trainer/programs?selected=program-1',
      );

      expect(
        pendingRoute.take(),
        '/trainer/programs?selected=program-1',
      );
      expect(pendingRoute.take(), isNull);
    });

    test('ignores routes outside the web workspace namespaces', () {
      final pendingRoute = PendingWebWorkspaceRoute();

      pendingRoute.remember('/login');

      expect(pendingRoute.take(), isNull);
    });

    test('retains canonical workout path and query through authentication', () {
      final pendingRoute = PendingWebWorkspaceRoute();

      pendingRoute.remember(
        '/athlete/workouts/instance-1?resume=notification',
      );
      pendingRoute.remember('/loading');

      expect(
        pendingRoute.take(),
        '/athlete/workouts/instance-1?resume=notification',
      );
    });

    testWidgets('router restores the complete workout URL after auth resolves',
        (
      tester,
    ) async {
      final pendingRoute = PendingWebWorkspaceRoute(
        '/athlete/workouts/instance-1?resume=notification',
      );
      final container = ProviderContainer(
        overrides: [
          appEntryStateProvider.overrideWith(
            (ref) => ref.watch(_testAppEntryStateProvider),
          ),
          pendingWebWorkspaceRouteProvider.overrideWithValue(pendingRoute),
          workoutInstanceRepositoryProvider.overrideWithValue(
            WorkoutInstanceRepository(firestore: FakeFirebaseFirestore()),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MercedesApp(),
        ),
      );
      await tester.pumpAndSettle();
      var router = container.read(routerProvider);
      router.go('/athlete/workouts/instance-1?resume=notification');
      await tester.pumpAndSettle();
      expect(router.routeInformationProvider.value.uri.path, '/login');

      container.read(_testAppEntryStateProvider.notifier).state =
          AppEntryState.ready;
      await tester.pumpAndSettle();
      router = container.read(routerProvider);

      expect(
        router.routeInformationProvider.value.uri.toString(),
        '/athlete/workouts/instance-1?resume=notification',
      );
    });

    testWidgets(
        'legacy completion URL redirects to the canonical athlete route',
        (tester) async {
      final container = ProviderContainer(
        overrides: [
          appEntryStateProvider.overrideWithValue(AppEntryState.ready),
          workoutInstanceRepositoryProvider.overrideWithValue(
            WorkoutInstanceRepository(firestore: FakeFirebaseFirestore()),
          ),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(routerProvider);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MercedesApp(),
        ),
      );
      router.go('/workouts/complete/instance-1');
      await tester.pumpAndSettle();

      expect(
        router.routeInformationProvider.value.uri.path,
        '/athlete/workouts/instance-1',
      );
    });
  });

  group('responsive web workspace', () {
    testWidgets('shows both modes and switches to the other namespace',
        (tester) async {
      _setViewport(tester, const Size(1280, 800));
      final preference = _FakeWebWorkspacePreference();
      final container = _readyContainer(preference);
      addTearDown(container.dispose);
      final router = container.read(routerProvider);
      router.go('/athlete/progress');

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MercedesApp(),
        ),
      );
      expect(find.byKey(authenticatedAppEntryKey), findsOneWidget);
      await tester.pumpAndSettle();

      expect(find.byKey(webWorkspaceModeSwitcherKey), findsOneWidget);
      expect(find.text('Athlete'), findsOneWidget);
      expect(find.text('Trainer'), findsOneWidget);
      expect(find.text('Today'), findsOneWidget);
      expect(find.text('My calendar'), findsOneWidget);
      expect(find.text('My programs'), findsOneWidget);
      expect(find.text('Workout history'), findsOneWidget);
      expect(find.text('Progress'), findsNWidgets(2));
      expect(find.text('Messages'), findsOneWidget);
      expect(find.text('Clients'), findsNothing);
      expect(find.text('Instruction library'), findsNothing);
      expect(
        router.routeInformationProvider.value.uri.path,
        '/athlete/progress',
      );

      await tester.tap(find.text('Trainer'));
      await tester.pumpAndSettle();

      expect(
        router.routeInformationProvider.value.uri.path,
        '/trainer/dashboard',
      );
      expect(find.text('Trainer dashboard'), findsOneWidget);
      expect(find.text('Clients'), findsOneWidget);
      expect(find.text('Instruction library'), findsOneWidget);
      expect(find.text('Workout library'), findsOneWidget);
      expect(find.text('Program library'), findsOneWidget);
      expect(find.text('Calendar & assignments'), findsOneWidget);
      expect(find.text('Today'), findsNothing);
      expect(find.text('My calendar'), findsNothing);
      expect(
        container.read(webWorkspaceModeProvider),
        WebWorkspaceMode.trainer,
      );
      expect(preference.writes, ['trainer']);
    });

    testWidgets('deep link selects and remembers its route mode',
        (tester) async {
      _setViewport(tester, const Size(1280, 800));
      final preference = _FakeWebWorkspacePreference();
      final container = _readyContainer(preference);
      addTearDown(container.dispose);
      final router = container.read(routerProvider);
      router.go('/trainer/dashboard');

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MercedesApp(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Trainer dashboard'), findsOneWidget);
      expect(
        container.read(webWorkspaceModeProvider),
        WebWorkspaceMode.trainer,
      );
      expect(preference.writes, ['trainer']);
    });

    testWidgets('athlete All includes today without the legacy schedule card',
        (tester) async {
      _setViewport(tester, const Size(1280, 800));
      final preference = _FakeWebWorkspacePreference();
      final container = _readyContainer(preference);
      addTearDown(container.dispose);
      final router = container.read(routerProvider);
      router.go('/athlete/today');

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MercedesApp(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(HomeScreenContent), findsOneWidget);
      expect(find.text('Dashboard'), findsOneWidget);
      expect(find.text('All'), findsOneWidget);
      expect(find.text("Today's Workouts"), findsNWidgets(2));
      expect(find.byKey(const Key('athlete-dashboard-section-todaysWorkouts')),
          findsOneWidget);
      expect(find.text('Comments'), findsOneWidget);
      expect(find.text('Reactions'), findsOneWidget);
      expect(find.text('My Schedule'), findsNothing);
      expect(find.text('Trainer Tools'), findsNothing);
      expect(find.text('Climbing progress'), findsNothing);
      expect(find.byKey(webWorkspaceModeSwitcherKey), findsOneWidget);
      expect(find.text('Athlete'), findsOneWidget);
      expect(find.text('Trainer'), findsOneWidget);
    });

    testWidgets('root restores the last selected web mode', (tester) async {
      _setViewport(tester, const Size(1280, 800));
      final preference = _FakeWebWorkspacePreference('trainer');
      final container = _readyContainer(preference);
      addTearDown(container.dispose);
      final router = container.read(routerProvider);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MercedesApp(),
        ),
      );
      expect(find.byKey(authenticatedAppEntryKey), findsOneWidget);
      await tester.pumpAndSettle();

      expect(
        router.routeInformationProvider.value.uri.path,
        '/trainer/dashboard',
      );
      expect(find.text('Trainer dashboard'), findsOneWidget);
    });

    testWidgets('placeholder destinations provide useful empty-state copy',
        (tester) async {
      _setViewport(tester, const Size(1280, 800));
      final preference = _FakeWebWorkspacePreference();
      final container = _readyContainer(preference);
      addTearDown(container.dispose);
      final router = container.read(routerProvider);
      router.go('/athlete/messages');

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MercedesApp(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Messages'), findsNWidgets(2));
      expect(
        find.text('Trainer and athlete conversations will be available here.'),
        findsOneWidget,
      );
    });

    testWidgets('phone drawer opens actual destinations and switches mode',
        (tester) async {
      _setViewport(tester, const Size(390, 844));
      final preference = _FakeWebWorkspacePreference();
      final container = _readyContainer(preference);
      addTearDown(container.dispose);
      final router = container.read(routerProvider);
      router.go('/athlete/today');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MercedesApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(NavigationRail), findsNothing);
      expect(find.byType(AppBar), findsOneWidget);
      expect(find.byType(HomeScreenContent), findsOneWidget);
      final dashboardScroll = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(HomeScreenContent),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      dashboardScroll.jumpTo(dashboardScroll.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.text('Trainer Tools'), findsNothing);
      expect(find.text('Climbing progress'), findsNothing);
      expect(find.text('Instruction Library'), findsNothing);
      expect(find.text('Workout Templates'), findsNothing);
      dashboardScroll.jumpTo(0);
      await tester.pumpAndSettle();
      expect(find.byKey(webWorkspaceModeSwitcherKey), findsNothing);
      final pageTypes = <WebWorkspaceDestination, Type>{
        WebWorkspaceDestination.athleteCalendar: CalendarScreen,
        WebWorkspaceDestination.athletePrograms: AthleteProgramsScreen,
        WebWorkspaceDestination.athleteHistory: AthleteWorkoutHistoryScreen,
        WebWorkspaceDestination.athleteProgress: ProgressHubScreen,
        WebWorkspaceDestination.athleteMessages: WebWorkspacePlaceholder,
        WebWorkspaceDestination.athleteToday: HomeScreenContent,
        WebWorkspaceDestination.trainerClients: TrainerClientWorkspaceScreen,
        WebWorkspaceDestination.trainerExercises: ExerciseListScreen,
        WebWorkspaceDestination.trainerWorkouts: WorkoutListScreen,
        WebWorkspaceDestination.trainerPrograms: ProgramListScreen,
        WebWorkspaceDestination.trainerCalendar: TrainerCalendarScreen,
        WebWorkspaceDestination.trainerDashboard: TrainerDashboardScreen,
      };
      for (final mode in WebWorkspaceMode.values) {
        if (mode == WebWorkspaceMode.trainer) {
          await tester.tap(find.byTooltip('Open navigation'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Trainer'));
          await tester.pumpAndSettle();
          expect(router.routeInformationProvider.value.uri.path,
              mode.initialLocation);
          expect(container.read(webWorkspaceModeProvider), mode);
          expect(find.byKey(webWorkspaceModeSwitcherKey), findsNothing);
        }
        final destinations = WebWorkspaceDestination.forMode(mode);
        for (final destination in destinations) {
          await tester.tap(find.byTooltip('Open navigation'));
          await tester.pumpAndSettle();
          for (final item in destinations) {
            expect(find.byKey(Key('workspace-destination-${item.name}')),
                findsOneWidget);
          }
          expect(find.text('Send feedback'), findsOneWidget);
          expect(find.text('Sign out'), findsOneWidget);
          final item =
              find.byKey(Key('workspace-destination-${destination.name}'));
          await tester.ensureVisible(item);
          await tester.tap(item);
          try {
            await tester.pumpAndSettle();
          } catch (error) {
            throw StateError('Opening ${destination.path}: $error');
          }
          expect(
              router.routeInformationProvider.value.uri.path, destination.path);
          expect(
              find.byType(mode == WebWorkspaceMode.trainer
                  ? WebWorkspacePlaceholder
                  : pageTypes[destination]!),
              findsOneWidget);
          if (mode == WebWorkspaceMode.trainer) {
            expect(find.text('Trainer workspace'), findsOneWidget);
            expect(find.byType(TrainerDashboardScreen), findsNothing);
          }
          expect(find.byType(AppBar), findsOneWidget);
          expect(find.byKey(webWorkspaceModeSwitcherKey), findsNothing);
          expect(find.byType(NavigationRail), findsNothing);
          await tester.tap(find.byTooltip('Open navigation'));
          await tester.pumpAndSettle();
          expect(tester.widget<ListTile>(item).selected, isTrue);
          await tester.tapAt(const Offset(380, 400));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }
      }
      await tester.tap(find.byTooltip('Open navigation'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Athlete'));
      await tester.pumpAndSettle();
      expect(router.routeInformationProvider.value.uri.path, '/athlete/today');
      expect(
          container.read(webWorkspaceModeProvider), WebWorkspaceMode.athlete);
      expect(preference.writes, ['trainer', 'athlete']);
    });

    for (final size in [const Size(390, 844), const Size(1280, 800)]) {
      testWidgets(
          'progress hub and nested climbing route at width ${size.width}',
          (tester) async {
        _setViewport(tester, size);
        final container = _readyContainer(_FakeWebWorkspacePreference());
        addTearDown(container.dispose);
        final router = container.read(routerProvider);
        router.go('/athlete/progress');
        await tester.pumpWidget(UncontrolledProviderScope(
          container: container,
          child: const MercedesApp(),
        ));
        await tester.pumpAndSettle();
        expect(find.byType(ProgressHubScreen), findsOneWidget);
        expect(find.byType(ClimbingProgressScreen), findsNothing);
        await tester.tap(find.byKey(const Key('progress-category-rpe')));
        await tester.pumpAndSettle();
        expect(router.routeInformationProvider.value.uri.path,
            '/athlete/progress/rpe');
        expect(find.byType(RpeProgressScreen), findsOneWidget);
        await tester.tap(find.byTooltip('Back to Progress'));
        await tester.pumpAndSettle();
        expect(find.byType(ProgressHubScreen), findsOneWidget);
        expect(find.text('Choose a category'), findsOneWidget);
        expect(find.text('Strength'), findsNothing);
        expect(find.text('Endurance'), findsNothing);
        await tester.tap(find.byKey(const Key('progress-category-climbing')));
        await tester.pumpAndSettle();
        expect(router.routeInformationProvider.value.uri.path,
            '/athlete/progress/climbing');
        expect(find.byType(ClimbingProgressScreen), findsOneWidget);
        expect(find.byType(ProgressHubScreen), findsNothing);
        expect(find.byTooltip('Refresh progress'), findsOneWidget);
        expect(router.canPop(), isTrue);
        await tester.tap(find.byTooltip('Back to Progress'));
        await tester.pumpAndSettle();
        expect(find.byType(ProgressHubScreen), findsOneWidget);
        await tester.tap(find.byKey(const Key('progress-category-climbing')));
        await tester.pumpAndSettle();
        if (size.width < webWorkspaceBreakpoint) {
          expect(find.byType(AppBar), findsOneWidget);
          await tester.tap(find.byTooltip('Open navigation'));
          await tester.pumpAndSettle();
          final progress =
              find.byKey(const Key('workspace-destination-athleteProgress'));
          expect(tester.widget<ListTile>(progress).selected, isTrue);
          await tester.tap(progress);
          await tester.pumpAndSettle();
        } else {
          final rail =
              tester.widget<NavigationRail>(find.byType(NavigationRail));
          expect(
              rail.selectedIndex,
              WebWorkspaceDestination.forMode(WebWorkspaceMode.athlete)
                  .indexOf(WebWorkspaceDestination.athleteProgress));
          await tester.tap(find.text('Progress'));
          await tester.pumpAndSettle();
        }
        expect(find.byType(ProgressHubScreen), findsOneWidget);
        router.go('/athlete/progress/climbing');
        await tester.pumpAndSettle();
        expect(find.byType(ClimbingProgressScreen), findsOneWidget);
        await tester.tap(find.byTooltip('Back to Progress'));
        await tester.pumpAndSettle();
        expect(router.routeInformationProvider.value.uri.path,
            '/athlete/progress');
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('phone root restores trainer instead of athlete dashboard',
        (tester) async {
      _setViewport(tester, const Size(390, 844));
      final container = _readyContainer(_FakeWebWorkspacePreference('trainer'));
      addTearDown(container.dispose);
      final router = container.read(routerProvider);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MercedesApp(),
      ));
      await tester.pumpAndSettle();
      expect(
          router.routeInformationProvider.value.uri.path, '/trainer/dashboard');
      expect(find.byType(WebWorkspacePlaceholder), findsOneWidget);
      expect(find.byType(TrainerDashboardScreen), findsNothing);
      expect(find.byType(HomeScreenContent), findsNothing);
      expect(find.byType(AppBar), findsOneWidget);
    });

    testWidgets('phone feedback and sign out close the drawer', (tester) async {
      _setViewport(tester, const Size(390, 844));
      final container = _readyContainer(_FakeWebWorkspacePreference());
      addTearDown(container.dispose);
      container.read(routerProvider).go('/athlete/progress');
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MercedesApp(),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open navigation'));
      await tester.pumpAndSettle();
      final feedback = find.text('Send feedback');
      await tester.ensureVisible(feedback);
      await tester.tap(feedback);
      await tester.pumpAndSettle();
      expect(find.byKey(webWorkspaceModeSwitcherKey), findsNothing);
      expect(find.text('Sign in to send feedback.'), findsOneWidget);
      await tester.tap(find.byTooltip('Open navigation'));
      await tester.pumpAndSettle();
      final signOut = find.text('Sign out');
      await tester.ensureVisible(signOut);
      await tester.tap(signOut);
      await tester.pumpAndSettle();
      expect(find.byKey(webWorkspaceModeSwitcherKey), findsNothing);
      expect(
          (container.read(authRepositoryProvider) as _WorkspaceAuthRepository)
              .signOutCalls,
          1);
    });

    testWidgets('signed-out web entry does not show the mode switch',
        (tester) async {
      _setViewport(tester, const Size(1280, 800));
      final container = ProviderContainer(
        overrides: [
          appEntryStateProvider.overrideWithValue(AppEntryState.signedOut),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MercedesApp(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Sign in with Google'), findsOneWidget);
      expect(find.byKey(webWorkspaceModeSwitcherKey), findsNothing);
    });
  });
}

ProviderContainer _readyContainer(
  WebWorkspacePreference preference,
) {
  return ProviderContainer(
    overrides: [
      appEntryStateProvider.overrideWithValue(AppEntryState.ready),
      authRepositoryProvider.overrideWithValue(_WorkspaceAuthRepository()),
      feedbackRepositoryProvider.overrideWithValue(null),
      authStateProvider.overrideWith((ref) => Stream.value(_WorkspaceUser())),
      userProfileProvider.overrideWith((ref) => Stream.value(null)),
      userProfileRepositoryProvider.overrideWithValue(
        UserProfileRepository(firestore: FakeFirebaseFirestore()),
      ),
      programRepositoryProvider.overrideWithValue(
        ProgramRepository(firestore: FakeFirebaseFirestore()),
      ),
      myEnrolledProgramsProvider.overrideWith((ref) => Future.value([])),
      ownerEnrollmentsProvider.overrideWith((ref) => Stream.value([])),
      athleteCalendarProvider.overrideWith((ref, range) => Stream.value([])),
      athleteScheduleProvider.overrideWith((ref, range) => Stream.value([])),
      athleteWorkoutHistoryProvider.overrideWith((ref) => Stream.value([])),
      myAthleteProgramInstancesProvider.overrideWith((ref) => Stream.value([])),
      trainerClientsProvider.overrideWith((ref) => Stream.value([])),
      activeTrainerClientNamesProvider.overrideWith((ref) => Future.value({})),
      exerciseTemplatesProvider.overrideWith((ref) => Stream.value([])),
      workoutTemplatesProvider.overrideWith((ref) => Stream.value([])),
      programsProvider.overrideWith((ref) => Stream.value([])),
      programFoldersProvider.overrideWith((ref) => Stream.value([])),
      webWorkspacePreferenceProvider.overrideWithValue(preference),
      trainerDashboardProvider.overrideWith(
        (ref) => Future.value(
          const TrainerDashboardPage(events: [], isBounded: false),
        ),
      ),
    ],
  );
}

void _setViewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

class _FakeWebWorkspacePreference implements WebWorkspacePreference {
  _FakeWebWorkspacePreference([this.value]);

  String? value;
  final List<String> writes = [];

  @override
  String? read() => value;

  @override
  void write(String mode) {
    value = mode;
    writes.add(mode);
  }
}

class _WorkspaceUser extends Fake implements User {
  @override
  String get uid => 'workspace-user';
  @override
  String? get email => 'workspace@example.test';
  @override
  String? get displayName => 'Workspace User';
  @override
  String? get photoURL => null;
}

class _WorkspaceAuthRepository extends Fake implements AuthRepository {
  int signOutCalls = 0;

  @override
  Future<void> signOut() async {
    signOutCalls++;
  }
}
