import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:stage5/core/user_facing_error.dart';
import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/auth/presentation/workspace_page_scaffold.dart';
import 'package:stage5/features/progress/data/activity_progress_repository.dart';
import 'package:stage5/features/progress/domain/activity_progress.dart';
import 'package:stage5/features/progress/domain/climbing_progress.dart';
import 'package:stage5/features/progress/presentation/climbing_progress_providers.dart';
import 'package:stage5/features/progress/presentation/progress_line_chart.dart';
import 'package:stage5/features/programs/presentation/program_providers.dart';
import 'package:stage5/features/workouts/data/workout_local_day.dart';
import 'package:stage5/features/workouts/presentation/workout_instance_providers.dart';
import 'package:stage5/features/workouts/presentation/workout_providers.dart';

final activityProgressRepositoryProvider =
    Provider((ref) => ActivityProgressRepository(
          instances: ref.watch(workoutInstanceRepositoryProvider),
          templates: ref.watch(workoutTemplateRepositoryProvider),
          programs: ref.watch(programRepositoryProvider),
        ));

final activityProgressProvider = FutureProvider.autoDispose
    .family<ActivityProgressReport, ProgressRange>((ref, range) {
  final user = ref.watch(authStateProvider).value;
  if (user == null) throw StateError('Sign in to view exercise progress.');
  return ref
      .watch(activityProgressRepositoryProvider)
      .load(athleteId: user.uid, range: range);
});

class ActivityProgressScreen extends ConsumerStatefulWidget {
  const ActivityProgressScreen({super.key});
  @override
  ConsumerState<ActivityProgressScreen> createState() =>
      _ActivityProgressState();
}

class _ActivityProgressState extends ConsumerState<ActivityProgressScreen> {
  final _selected = <ActivitySelectionKey>{};
  String _search = '';
  String? _athleteId;
  ProgressPreset? _preset = ProgressPreset.month;
  late ProgressRange _range;

  @override
  void initState() {
    super.initState();
    _range = ProgressPreset.month.range(ref.read(progressClockProvider)());
  }

  Future<void> _customRange() async {
    final now = ref.read(progressClockProvider)();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: now,
      initialDateRange: DateTimeRange(start: _range.start, end: _range.end),
      helpText: 'Select 1 to 366 days',
    );
    if (picked == null || !mounted) return;
    try {
      final range = ProgressRange(start: picked.start, end: picked.end);
      setState(() {
        _range = range;
        _preset = null;
      });
    } on ArgumentError catch (error) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(userFacingError(error,
              fallback: 'Select a date range of 1 to 366 days.'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final athleteId = ref.watch(authStateProvider).value?.uid;
    if (_athleteId != athleteId) {
      _selected.clear();
      _athleteId = athleteId;
    }
    final report = ref.watch(activityProgressProvider(_range));
    return WorkspacePageScaffold(
      appBar: AppBar(title: const Text('Exercise progress'), actions: [
        IconButton(
            tooltip: 'Back to Progress',
            icon: const Icon(Icons.arrow_back),
            onPressed: () => context.go('/athlete/progress')),
        IconButton(
            tooltip: 'Refresh progress',
            icon: const Icon(Icons.refresh),
            onPressed: () {
              if (_preset != null) {
                setState(() =>
                    _range = _preset!.range(ref.read(progressClockProvider)()));
              }
              ref.invalidate(activityProgressProvider(_range));
            }),
      ]),
      body: ListView(
          key: const Key('activity-progress-scroll'),
          padding: const EdgeInsets.all(20),
          children: [
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final preset in ProgressPreset.values)
                ChoiceChip(
                    label: Text(preset.label),
                    selected: _preset == preset,
                    onSelected: (_) => setState(() {
                          _preset = preset;
                          _range =
                              preset.range(ref.read(progressClockProvider)());
                        })),
              ActionChip(
                  label: const Text('Custom dates'), onPressed: _customRange),
            ]),
            const SizedBox(height: 12),
            Text(_range.label),
            const SizedBox(height: 12),
            report.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => Column(children: [
                const Text('Unable to load exercise progress'),
                Text(userFacingError(error,
                    fallback: 'Check your connection and try again.')),
                TextButton(
                    onPressed: () =>
                        ref.invalidate(activityProgressProvider(_range)),
                    child: const Text('Retry')),
              ]),
              data: (data) => _content(data),
            ),
          ]),
    );
  }

  Widget _content(ActivityProgressReport report) {
    if (report.observations.isEmpty) {
      return const Text('No completed exercises in this date range.');
    }
    final choices = report.activities.entries.where((entry) =>
        entry.value.sourceLabel.toLowerCase().contains(_search.toLowerCase()));
    final groups =
        <String, List<MapEntry<ActivitySelectionKey, ActivityObservation>>>{};
    for (final entry in choices) {
      groups.putIfAbsent(entry.value.programLabel, () => []).add(entry);
    }
    final selected = report.selected(_selected);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextField(
          key: const Key('activity-progress-search'),
          decoration:
              const InputDecoration(labelText: 'Search exercises or workouts'),
          onChanged: (text) => setState(() => _search = text)),
      const SizedBox(height: 12),
      const Text('Choose exercises to combine for this view'),
      TextButton(
          onPressed: () => setState(_selected.clear),
          child: const Text('Clear selection')),
      for (final group in groups.entries)
        ExpansionTile(
            key: PageStorageKey(group.key),
            initiallyExpanded: true,
            title: Text(group.key),
            children: [
              for (final entry in group.value)
                CheckboxListTile(
                  key: ValueKey(entry.key),
                  title: Text(entry.value.name),
                  subtitle: Text(_selectionLabel(report, entry)),
                  value: _selected.contains(entry.key),
                  onChanged: (include) => setState(() {
                    if (include == true) {
                      _selected.add(entry.key);
                    } else {
                      _selected.remove(entry.key);
                    }
                  }),
                ),
            ]),
      if (choices.isEmpty) const Text('No matching exercises.'),
      const SizedBox(height: 20),
      if (selected.isEmpty)
        const Text('Select exercises to see their recorded progress.')
      else ...[
        for (final metric in ActivityMetric.values)
          if (selected.any((o) => metric.value(o) != null))
            _ActivityChart(
                metric: metric,
                observations: selected,
                onOpen: (observation) => context
                    .push('/athlete/workouts/${observation.instance.id}')),
        const SizedBox(height: 12),
        Text('Recorded history', style: Theme.of(context).textTheme.titleLarge),
        for (final observation in selected.reversed)
          ListTile(
            title:
                Text('${calendarDate(observation.date)} - ${observation.name}'),
            subtitle: Text(
                '${observation.sourceLabel}\n${_resultLabel(observation)}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () =>
                context.push('/athlete/workouts/${observation.instance.id}'),
          ),
      ],
    ]);
  }

  String _selectionLabel(ActivityProgressReport report,
      MapEntry<ActivitySelectionKey, ActivityObservation> entry) {
    final recordings =
        report.observations.where((o) => o.selectionKey == entry.key).toList();
    final similar = report.activities.values.where((o) =>
        o.programLabel == entry.value.programLabel &&
        o.workoutName == entry.value.workoutName &&
        o.name == entry.value.name);
    final detail = similar.length > 1
        ? ' · ${calendarDate(recordings.first.date)} to '
            '${calendarDate(recordings.last.date)}'
        : '';
    final repeated = similar.toList()
      ..sort((a, b) {
        final version = a.instance.workoutTemplateVersion
            .compareTo(b.instance.workoutTemplateVersion);
        if (version != 0) return version;
        final block = a.block.sortOrder.compareTo(b.block.sortOrder);
        return block == 0
            ? a.slot.sortOrder.compareTo(b.slot.sortOrder)
            : block;
      });
    final position = similar.length > 1
        ? ' · ${entry.value.name} (${repeated.indexWhere((o) => o.selectionKey == entry.key) + 1})'
        : '';
    return '${entry.value.workoutName}$position$detail · ${recordings.length} recordings';
  }

  String _resultLabel(ActivityObservation observation) {
    final actual = observation.actual;
    if (observation.setResult != null) {
      return '${observation.recordingLabel}: ${observation.setResult!.reps} reps / '
          '${observation.setResult!.weight} lb';
    }
    final parts = [
      if (actual?.sets != null) '${actual!.sets} sets',
      if (actual?.reps != null) '${actual!.reps} reps',
      if (actual?.weight != null) '${actual!.weight} lb',
      if (actual?.durationSeconds != null) '${actual!.durationSeconds} seconds',
      if (actual?.roundsCompleted != null) '${actual!.roundsCompleted} rounds',
      if (actual?.notes != null) actual!.notes!,
    ];
    return parts.isEmpty
        ? 'No recorded result'
        : '${observation.recordingLabel.isEmpty ? '' : '${observation.recordingLabel}: '}${parts.join(' / ')}';
  }
}

class _ActivityChart extends StatelessWidget {
  const _ActivityChart(
      {required this.metric, required this.observations, required this.onOpen});
  final ActivityMetric metric;
  final List<ActivityObservation> observations;
  final ValueChanged<ActivityObservation> onOpen;

  @override
  Widget build(BuildContext context) {
    return Card(
        child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(metric.label,
                      style: Theme.of(context).textTheme.titleMedium),
                  const Text('Recorded results, oldest to newest.'),
                  const SizedBox(height: 8),
                  KeyedSubtree(
                    key: Key('activity-chart-${metric.name}'),
                    child: ProgressLineChart(
                      keyPrefix: 'exercise-${metric.name}',
                      ranges: [
                        for (final observation in observations)
                          ProgressRange(
                              start: observation.date, end: observation.date),
                      ],
                      interval: ProgressInterval.day,
                      series: [
                        ProgressLineSeries(
                          id: metric.name,
                          label: metric.label,
                          values: observations.map(metric.value).toList(),
                        ),
                      ],
                      onTap: (index, _) {
                        if (metric.value(observations[index]) != null) {
                          onOpen(observations[index]);
                        }
                      },
                    ),
                  ),
                ])));
  }
}
