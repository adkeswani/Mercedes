import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:stage5/features/auth/presentation/workspace_page_scaffold.dart';

class ProgressHubScreen extends StatelessWidget {
  const ProgressHubScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return WorkspacePageScaffold(
      appBar: AppBar(title: const Text('Progress')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            'Choose a category',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              key: const Key('progress-category-profiles'),
              leading: const Icon(Icons.radar),
              title: const Text('Profiles'),
              subtitle:
                  const Text('Create custom spider charts with your own axes'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.go('/athlete/progress/profiles'),
            ),
          ),
          Card(
            child: ListTile(
              key: const Key('progress-category-climbing'),
              leading: const Icon(Icons.terrain_outlined),
              title: const Text('Climbing'),
              subtitle: const Text(
                'Review sessions, grades, sends, and circuit completion',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.go('/athlete/progress/climbing'),
            ),
          ),
          Card(
            child: ListTile(
              key: const Key('progress-category-rpe'),
              leading: const Icon(Icons.monitor_heart_outlined),
              title: const Text('RPE Progress'),
              subtitle: const Text('Track workout effort over time'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.go('/athlete/progress/rpe'),
            ),
          ),
          Card(
            child: ListTile(
              key: const Key('progress-category-activity'),
              leading: const Icon(Icons.fitness_center),
              title: const Text('Exercise progress'),
              subtitle:
                  const Text('Combine recorded exercises across workouts'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.go('/athlete/progress/activities'),
            ),
          ),
        ],
      ),
    );
  }
}
