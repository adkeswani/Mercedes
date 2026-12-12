import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:stage5/core/enums.dart';
import 'package:stage5/core/user_facing_error.dart';
import 'package:stage5/features/auth/presentation/workspace_page_scaffold.dart';
import 'package:stage5/features/progress/domain/climbing_progress.dart';
import 'package:stage5/features/progress/presentation/climbing_progress_providers.dart';
import 'package:stage5/features/progress/presentation/rpe_progress_chart.dart';
import 'package:stage5/features/progress/presentation/rpe_progress_providers.dart';

class RpeProgressScreen extends ConsumerStatefulWidget {
  const RpeProgressScreen({super.key});

  @override
  ConsumerState<RpeProgressScreen> createState() => _RpeProgressScreenState();
}

class _RpeProgressScreenState extends ConsumerState<RpeProgressScreen> {
  ProgressPreset? _preset = ProgressPreset.month;
  ProgressInterval _interval = ProgressInterval.week;
  late ProgressRange _range;
  final _excluded = <(String, String)>{};

  @override
  void initState() {
    super.initState();
    _range = ProgressPreset.month.range(ref.read(progressClockProvider)());
  }

  Future<void> _pickDates() async {
    final now = ref.read(progressClockProvider)();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime(now.year, now.month, now.day),
      initialDateRange: DateTimeRange(start: _range.start, end: _range.end),
      helpText: 'Select 1 to 366 days',
    );
    if (picked == null || !mounted) {
      return;
    }
    try {
      final range = ProgressRange(start: picked.start, end: picked.end);
      setState(() {
        _preset = null;
        _range = range;
      });
    } on ArgumentError {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Select a date range of 1 to 366 days.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) => WorkspacePageScaffold(
        appBar: AppBar(
          title: const Text('RPE Progress'),
          actions: [
            IconButton(
              tooltip: 'Back to Progress',
              onPressed: () => context.canPop()
                  ? context.pop()
                  : context.go('/athlete/progress'),
              icon: const Icon(Icons.arrow_back),
            ),
            IconButton(
              tooltip: 'Refresh progress',
              onPressed: () {
                if (_preset != null) {
                  setState(
                    () => _range =
                        _preset!.range(ref.read(progressClockProvider)()),
                  );
                }
                ref.invalidate(rpeProgressProvider(_range));
              },
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: ListView(
          key: const Key('rpe-progress-scroll'),
          padding: const EdgeInsets.all(20),
          children: [
            const Text(
              'Compare overall effort across your completed workouts.',
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final preset in ProgressPreset.values)
                  ChoiceChip(
                    key: Key('rpe-range-${preset.name}'),
                    label: Text(preset.label),
                    selected: _preset == preset,
                    onSelected: (_) => setState(() {
                      _preset = preset;
                      _range = preset.range(ref.read(progressClockProvider)());
                    }),
                  ),
                ActionChip(
                  key: const Key('rpe-custom-range'),
                  label: Text(
                    _preset == null ? 'Custom range selected' : 'Custom dates',
                  ),
                  avatar: const Icon(Icons.date_range),
                  onPressed: _pickDates,
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(_range.label),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text('Chart interval'),
                for (final interval in ProgressInterval.values)
                  ChoiceChip(
                    key: Key('rpe-interval-${interval.name}'),
                    label: Text(interval.label),
                    selected: _interval == interval,
                    onSelected: (_) => setState(() => _interval = interval),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            ref.watch(rpeProgressProvider(_range)).when(
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (error, _) => Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Unable to load RPE progress'),
                          Text(
                            userFacingError(
                              error,
                              fallback: 'Check your connection and try again.',
                            ),
                          ),
                          TextButton(
                            onPressed: () =>
                                ref.invalidate(rpeProgressProvider(_range)),
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    ),
                  ),
                  data: (report) {
                    final selected = report.excluding(_excluded);
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (report.observations.isEmpty)
                          const Text('No completed workouts in this range.')
                        else
                          Card(
                            child: ExpansionTile(
                              key: const Key('rpe-workout-selector'),
                              title: const Text('Choose workouts'),
                              subtitle: Text(
                                  '${selected.observations.length} of '
                                  '${report.observations.length} workouts included in this range'),
                              children: [
                                Wrap(
                                  spacing: 8,
                                  children: [
                                    TextButton(
                                      onPressed: () => setState(() {
                                        _excluded.removeAll(
                                          report.observations
                                              .map((item) => item.selectionKey),
                                        );
                                      }),
                                      child: const Text('Include all workouts'),
                                    ),
                                    TextButton(
                                      onPressed: () => setState(() {
                                        _excluded.addAll(
                                          report.observations
                                              .map((item) => item.selectionKey),
                                        );
                                      }),
                                      child: const Text('Exclude all workouts'),
                                    ),
                                  ],
                                ),
                                for (final item in report.observations.reversed)
                                  CheckboxListTile(
                                    key: Key('rpe-include-${item.instanceId}'),
                                    controlAffinity:
                                        ListTileControlAffinity.leading,
                                    title: Text(
                                      '${item.workoutName} · ${item.date.toString().substring(0, 16)}',
                                    ),
                                    subtitle: Text(
                                        '${item.workoutType.label} · ${item.programLabel}\n'
                                        'RPE ${item.recordedRpe ?? 'not recorded'}'),
                                    value:
                                        !_excluded.contains(item.selectionKey),
                                    onChanged: (include) => setState(() {
                                      if (include == true) {
                                        _excluded.remove(item.selectionKey);
                                      } else {
                                        _excluded.add(item.selectionKey);
                                      }
                                    }),
                                  ),
                              ],
                            ),
                          ),
                        if (report.observations.isNotEmpty &&
                            selected.observations.isEmpty)
                          const Text('No workouts selected for this range.'),
                        RpeProgressChart(report: selected, interval: _interval),
                      ],
                    );
                  },
                ),
          ],
        ),
      );
}
