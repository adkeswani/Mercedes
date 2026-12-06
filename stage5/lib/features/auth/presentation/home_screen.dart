import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:stage5/core/user_facing_error.dart';
import 'package:stage5/features/athlete_dashboard/presentation/athlete_dashboard_view.dart';
import 'package:stage5/features/auth/presentation/auth_providers.dart';

class HomeScreenContent extends ConsumerWidget {
  const HomeScreenContent({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authState = ref.watch(authStateProvider);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // User greeting
        authState.when(
          data: (user) => Row(
            children: [
              if (user?.photoURL != null)
                CircleAvatar(
                  radius: 24,
                  backgroundImage: NetworkImage(user!.photoURL!),
                ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Welcome, ${user?.displayName ?? 'User'}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(
                      user?.email ?? '',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          loading: () => const CircularProgressIndicator(),
          error: (e, stackTrace) => Text(userFacingError(e,
              stackTrace: stackTrace,
              fallback: 'Could not load your account. Please try again.')),
        ),

        const SizedBox(height: 24),

        // ── Dashboard section ──
        Text('Dashboard', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        const AthleteDashboardView(),
      ],
    );
  }
}
