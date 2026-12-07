import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:stage5/core/enums.dart';
import 'package:stage5/core/user_facing_error.dart';
import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/library/domain/library_metadata.dart';
import 'package:stage5/features/programs/domain/program.dart';
import 'package:stage5/features/programs/presentation/enrollment_providers.dart';
import 'package:stage5/features/programs/presentation/program_providers.dart';
import 'package:stage5/features/programs/presentation/workout_picker.dart';
import 'package:stage5/features/workouts/domain/workout_instance.dart';
import 'package:stage5/features/workouts/presentation/workout_providers.dart';

/// Sentinel value for the "create a new folder" option in the folder dropdown.
const _kNewFolderSentinel = '__new_folder__';

/// Builder screen for creating/editing a program.
///
/// Collects header info (name, description, type) and manages a local draft
/// of workout references. Changes are only persisted on Publish.
class ProgramBuilderScreen extends ConsumerStatefulWidget {
  const ProgramBuilderScreen({super.key, this.programId, this.copyFromId});

  final String? programId;

  /// When set, pre-populates the draft with workouts from this program.
  final String? copyFromId;

  bool get isEditing => programId != null;

  @override
  ConsumerState<ProgramBuilderScreen> createState() =>
      _ProgramBuilderScreenState();
}

class _ProgramBuilderScreenState extends ConsumerState<ProgramBuilderScreen> {
  final _nameController = TextEditingController();
  final _descriptionController = TextEditingController();
  ProgramType _programType = ProgramType.assignable;
  bool _isLoading = false;
  bool _didLoad = false;
  bool _isSystem = false;
  String? _ownerId;
  String? _folderId;

  @override
  void dispose() {
    _nameController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      ref.read(programDraftProvider.notifier).clear();
    });
  }

  Future<void> _loadExisting() async {
    if (_didLoad || !widget.isEditing) return;
    _didLoad = true;

    final repo = ref.read(programRepositoryProvider);
    final program = await repo.getById(widget.programId!);
    if (program == null || !mounted) return;
    if (program.isSystem) {
      setState(() => _isSystem = true);
      return;
    }

    _nameController.text = program.name;
    _descriptionController.text = program.description ?? '';
    setState(() {
      _programType = program.type;
      _ownerId = program.ownerId;
      _folderId = program.folderId;
    });

    // If copying from another program, load its workouts
    final source = resolveLibraryEditorSource(
      targetTemplateId: widget.programId!,
      targetVersion: program.currentVersion,
      routeSourceTemplateId: widget.copyFromId,
      provenance: program.provenance,
    );
    final sourceVersion = source.version ??
        (await repo.getById(source.templateId))?.currentVersion ??
        0;
    if (sourceVersion > 0) {
      final version = await repo.getVersion(
        source.templateId,
        sourceVersion,
      );
      if (version != null && mounted) {
        ref.read(programDraftProvider.notifier).load(version.entries);
      }
    }
  }

  Future<void> _createAndEnter() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Name is required')),
      );
      return;
    }

    // Check for duplicate name
    final existing = ref.read(programsProvider).valueOrNull ?? [];
    if (existing.any((p) => p.name == name)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('A program with that name already exists'),
          ),
        );
      }
      return;
    }

    final uid = ref.read(authStateProvider).value?.uid;
    if (uid == null) return;

    setState(() => _isLoading = true);
    try {
      final repo = ref.read(programRepositoryProvider);
      final id = await repo.create(
        name: name,
        type: _programType,
        userId: uid,
        description: _descriptionController.text.trim().isEmpty
            ? null
            : _descriptionController.text.trim(),
        folderId: _folderId,
      );
      if (mounted) {
        context.pushReplacement('/programs/$id');
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(userFacingError(e,
                  fallback:
                      'Could not create the program. Please try again.'))),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _saveHeader() async {
    if (!widget.isEditing) return;
    if (_nameController.text.trim().isEmpty) return;

    final uid = ref.read(authStateProvider).value?.uid;
    if (uid == null) return;

    final repo = ref.read(programRepositoryProvider);
    await repo.update(
      id: widget.programId!,
      name: _nameController.text.trim(),
      userId: uid,
      description: _descriptionController.text.trim().isEmpty
          ? null
          : _descriptionController.text.trim(),
    );
  }

  Future<void> _publish() async {
    final uid = ref.read(authStateProvider).value?.uid;
    if (uid == null) return;

    final workouts = ref.read(programDraftProvider);
    if (workouts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add at least one workout first')),
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      await _saveHeader();

      final repo = ref.read(programRepositoryProvider);
      final version = await repo.publishVersion(
        programId: widget.programId!,
        entries: workouts,
        userId: uid,
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Published version $version')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(userFacingError(e,
                  fallback:
                      'Could not publish the program. Check the workouts and try again.'))),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _addWorkout() async {
    final result = await showWorkoutPicker(context, ref);
    if (result == null || !mounted) return;

    final offset = await _pickDayOffset();
    if (offset == null) return;

    final workouts = ref.read(programDraftProvider);
    ref.read(programDraftProvider.notifier).addWorkout(
          ProgramScheduleEntry(
            workoutTemplateId: result.id,
            workoutTemplateVersion: result.currentVersion,
            dayOffset: offset,
            sortOrder: workouts.length,
            workoutName: result.name,
          ),
        );
  }

  /// Picks a workout then generates entries across recurring day offsets.
  void _generateRecurring() async {
    final result = await showWorkoutPicker(context, ref);
    if (result == null || !mounted) return;

    final offsets = await showDialog<List<int>>(
      context: context,
      builder: (_) => const _RecurrenceGeneratorDialog(),
    );
    if (offsets == null || offsets.isEmpty) return;

    final entries = [
      for (final offset in offsets)
        ProgramScheduleEntry(
          workoutTemplateId: result.id,
          workoutTemplateVersion: result.currentVersion,
          dayOffset: offset,
          sortOrder: 0,
          workoutName: result.name,
        ),
    ];
    ref.read(programDraftProvider.notifier).addAll(entries);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Added ${entries.length} occurrences')),
      );
    }
  }

  /// Shows a day picker (Day 1 = program start date), returning the chosen
  /// zero-based day offset (or null). Day N maps to offset N - 1.
  Future<int?> _pickDayOffset({int initial = 0}) {
    var offset = initial;
    return showDialog<int>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            return AlertDialog(
              title: const Text('Choose day'),
              content: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Day '),
                  DropdownButton<int>(
                    value: offset,
                    items: [
                      for (var d = 0; d < 182; d++)
                        DropdownMenuItem(value: d, child: Text('${d + 1}')),
                    ],
                    onChanged: (v) {
                      if (v != null) setLocal(() => offset = v);
                    },
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(offset),
                  child: const Text('OK'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  /// Compact relative-week calendar overview of the draft schedule, showing
  /// the workout name(s) on each day so owners can see what they've assigned.
  Widget _buildScheduleCalendar(
    BuildContext context,
    List<ProgramScheduleEntry> entries,
  ) {
    // Resolve template names for entries lacking a denormalized workoutName.
    final templates =
        ref.watch(workoutTemplatesProvider).valueOrNull ?? const [];
    final nameById = {for (final t in templates) t.id: t.name};
    String nameFor(ProgramScheduleEntry e) =>
        e.workoutName ?? nameById[e.workoutTemplateId] ?? 'Workout';

    final byOffset = <int, List<String>>{};
    var maxOffset = 0;
    for (final e in entries) {
      byOffset.putIfAbsent(e.dayOffset, () => []).add(nameFor(e));
      if (e.dayOffset > maxOffset) maxOffset = e.dayOffset;
    }
    final weeks = maxOffset ~/ 7 + 1;
    final theme = Theme.of(context);

    final weekRows = <Widget>[];
    for (var w = 0; w < weeks; w++) {
      final dayCells = <Widget>[
        for (var d = 0; d < 7; d++)
          Expanded(
            child: Container(
              margin: const EdgeInsets.all(2),
              padding: const EdgeInsets.all(4),
              constraints: const BoxConstraints(minHeight: 52),
              decoration: BoxDecoration(
                color: (byOffset[w * 7 + d] ?? const []).isEmpty
                    ? null
                    : theme.colorScheme.primaryContainer,
                border: Border.all(color: theme.dividerColor),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Day ${w * 7 + d + 1}',
                    style: theme.textTheme.labelSmall
                        ?.copyWith(fontWeight: FontWeight.bold),
                  ),
                  for (final n in byOffset[w * 7 + d] ?? const [])
                    Text(
                      n,
                      style: theme.textTheme.labelSmall,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
          ),
      ];
      weekRows.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 52,
                child: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    'Days ${w * 7 + 1}-${w * 7 + 7}',
                    style: theme.textTheme.labelSmall
                        ?.copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
              Expanded(child: Row(children: dayCells)),
            ],
          ),
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: weekRows,
        ),
      ),
    );
  }

  /// Builds day-grouped schedule sections from the draft entries.
  List<Widget> _buildScheduleGroups(
    BuildContext context,
    List<ProgramScheduleEntry> entries,
    bool isOwner,
  ) {
    final indexed = [
      for (var i = 0; i < entries.length; i++) (index: i, entry: entries[i]),
    ];
    indexed.sort((a, b) {
      final byDay = a.entry.dayOffset.compareTo(b.entry.dayOffset);
      return byDay != 0
          ? byDay
          : a.entry.sortOrder.compareTo(b.entry.sortOrder);
    });

    final widgets = <Widget>[];
    int? currentDay;
    for (final item in indexed) {
      if (item.entry.dayOffset != currentDay) {
        currentDay = item.entry.dayOffset;
        widgets.add(
          Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 4),
            child: Text(
              dayLabel(item.entry.dayOffset),
              style: Theme.of(context)
                  .textTheme
                  .titleSmall
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
          ),
        );
      }
      final idx = item.index;
      widgets.add(
        _WorkoutCard(
          key: ValueKey(
            '${item.entry.workoutTemplateId}_${item.entry.sortOrder}',
          ),
          workout: item.entry,
          isOwner: isOwner,
          onEditDay: isOwner
              ? () async {
                  final newOffset =
                      await _pickDayOffset(initial: item.entry.dayOffset);
                  if (newOffset != null) {
                    ref
                        .read(programDraftProvider.notifier)
                        .setDayOffset(idx, newOffset);
                  }
                }
              : null,
          onRemove: isOwner
              ? () => ref.read(programDraftProvider.notifier).removeAt(idx)
              : null,
        ),
      );
    }
    return widgets;
  }

  Widget _buildFolderSelector() {
    final foldersAsync = ref.watch(programFoldersProvider);
    final folders = foldersAsync.valueOrNull ?? [];
    final value = folders.any((f) => f.id == _folderId) ? _folderId : null;
    return DropdownButtonFormField<String?>(
      key: ValueKey('folder-picker-$value'),
      initialValue: value,
      decoration: const InputDecoration(labelText: 'Folder'),
      items: [
        const DropdownMenuItem(value: null, child: Text('None')),
        for (final f in folders)
          DropdownMenuItem(value: f.id, child: Text(f.name)),
        const DropdownMenuItem(
          value: _kNewFolderSentinel,
          child: Text('+ New folder…'),
        ),
      ],
      onChanged: _onFolderSelected,
    );
  }

  Future<void> _onFolderSelected(String? value) async {
    final uid = ref.read(authStateProvider).value?.uid;
    if (uid == null) return;

    String? targetFolderId;
    if (value == _kNewFolderSentinel) {
      final name = await _promptFolderName();
      if (name == null || name.trim().isEmpty) return;
      targetFolderId = await ref
          .read(programFolderRepositoryProvider)
          .create(name: name.trim(), userId: uid);
    } else {
      targetFolderId = value;
    }

    if (widget.isEditing) {
      await ref.read(programRepositoryProvider).setFolder(
            id: widget.programId!,
            folderId: targetFolderId,
            userId: uid,
          );
    }
    if (mounted) setState(() => _folderId = targetFolderId);
  }

  Future<String?> _promptFolderName() {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New folder'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Folder name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('Create'),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleProgramType() async {
    if (!widget.isEditing) return;
    final uid = ref.read(authStateProvider).value?.uid;
    if (uid == null) return;

    final newType = _programType == ProgramType.assignable
        ? ProgramType.personal
        : ProgramType.assignable;

    // Block assignable → personal if athletes are enrolled
    if (newType == ProgramType.personal) {
      final enrollmentRepo = ref.read(enrollmentRepositoryProvider);
      final enrollments = await enrollmentRepo
          .watchEnrollments(widget.programId!, ownerId: uid)
          .first;
      if (enrollments.isNotEmpty && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Remove all enrolled athletes before switching to personal',
            ),
          ),
        );
        return;
      }
    }

    final repo = ref.read(programRepositoryProvider);
    await repo.updateType(
      id: widget.programId!,
      type: newType,
      userId: uid,
    );
    if (mounted) setState(() => _programType = newType);
  }

  Future<void> _deleteProgram() async {
    // Block deletion if athletes are enrolled
    if (_programType == ProgramType.assignable) {
      final uid = ref.read(authStateProvider).value?.uid;
      if (uid == null) return;
      final enrollmentRepo = ref.read(enrollmentRepositoryProvider);
      final enrollments = await enrollmentRepo
          .watchEnrollments(widget.programId!, ownerId: uid)
          .first;
      if (enrollments.isNotEmpty && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Remove all enrolled athletes before deleting this program',
            ),
          ),
        );
        return;
      }
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete program?'),
        content: const Text('This action cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final uid = ref.read(authStateProvider).value?.uid;
    if (uid == null) return;

    await ref.read(programRepositoryProvider).softDelete(
          widget.programId!,
          uid,
        );
    if (mounted) context.pop();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isEditing && !_didLoad) {
      _loadExisting();
    }
    if (_isSystem) {
      return Scaffold(
        appBar: AppBar(title: const Text('Individual workouts')),
        body: const Center(
          child:
              Text('Schedule individual workouts from your Workout Library.'),
        ),
      );
    }

    final workouts = ref.watch(programDraftProvider);

    if (!widget.isEditing) {
      return _buildCreationForm();
    }

    final uid = ref.watch(authStateProvider).value?.uid;
    final isOwner = _ownerId != null && _ownerId == uid;

    return Scaffold(
      appBar: AppBar(
        title: Text(isOwner ? 'Program Builder' : 'Program Details'),
        actions: [
          if (isOwner)
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Delete program',
              onPressed: _isLoading ? null : _deleteProgram,
            ),
          if (isOwner)
            TextButton(
              onPressed: _isLoading ? null : _publish,
              child: _isLoading
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Publish'),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _nameController,
            decoration: const InputDecoration(labelText: 'Program Name'),
            textCapitalization: TextCapitalization.words,
            onChanged: isOwner ? (_) => _saveHeader() : null,
            readOnly: !isOwner,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _descriptionController,
            decoration: const InputDecoration(labelText: 'Description'),
            maxLines: 3,
            onChanged: isOwner ? (_) => _saveHeader() : null,
            readOnly: !isOwner,
          ),
          if (isOwner) ...[
            const SizedBox(height: 16),
            SwitchListTile(
              title: Text(
                _programType == ProgramType.assignable
                    ? 'Assignable'
                    : 'Personal',
              ),
              subtitle: Text(
                _programType == ProgramType.assignable
                    ? 'Athletes can be enrolled'
                    : 'Self-use only',
              ),
              value: _programType == ProgramType.assignable,
              onChanged: (_) => _toggleProgramType(),
            ),
            const SizedBox(height: 8),
            _buildFolderSelector(),
          ],
          const SizedBox(height: 24),
          // Schedule (relative day offsets)
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Schedule',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (isOwner)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextButton.icon(
                      onPressed: _generateRecurring,
                      icon: const Icon(Icons.repeat, size: 18),
                      label: const Text('Recurring'),
                    ),
                    TextButton.icon(
                      onPressed: _addWorkout,
                      icon: const Icon(Icons.add),
                      label: const Text('Add'),
                    ),
                  ],
                ),
            ],
          ),
          if (workouts.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 32),
              child: Center(
                child: Text('No workouts scheduled yet'),
              ),
            )
          else ...[
            const SizedBox(height: 8),
            _buildScheduleCalendar(context, workouts),
            ..._buildScheduleGroups(context, workouts, isOwner),
          ],
        ],
      ),
    );
  }

  Widget _buildCreationForm() {
    return Scaffold(
      appBar: AppBar(title: const Text('New Program')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(labelText: 'Program Name'),
              textCapitalization: TextCapitalization.words,
              autofocus: true,
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _descriptionController,
              decoration: const InputDecoration(labelText: 'Description'),
              maxLines: 3,
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<ProgramType>(
              initialValue: _programType,
              decoration: const InputDecoration(labelText: 'Program Type'),
              items: ProgramType.values.map((type) {
                return DropdownMenuItem(
                  value: type,
                  child: Text(
                    type == ProgramType.assignable
                        ? 'Assignable (can enroll athletes)'
                        : 'Personal (self-use only)',
                  ),
                );
              }).toList(),
              onChanged: (value) {
                if (value != null) setState(() => _programType = value);
              },
            ),
            const SizedBox(height: 16),
            _buildFolderSelector(),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: _isLoading ? null : _createAndEnter,
              child: _isLoading
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Create & Start Building'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Card for a single workout in the builder's schedule.
class _WorkoutCard extends ConsumerWidget {
  const _WorkoutCard({
    required super.key,
    required this.workout,
    required this.isOwner,
    this.onEditDay,
    this.onRemove,
  });

  final ProgramScheduleEntry workout;
  final bool isOwner;
  final VoidCallback? onEditDay;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Prefer denormalized name from the published version snapshot
    if (workout.workoutName != null) {
      return _buildCard(context, ref, workout.workoutName!);
    }

    // For owners, fall back to live stream of own templates
    if (isOwner) {
      final workoutsAsync = ref.watch(workoutTemplatesProvider);
      final name = workoutsAsync.whenOrNull(
            data: (templates) {
              final match = templates
                  .where((t) => t.id == workout.workoutTemplateId)
                  .toList();
              return match.isNotEmpty ? match.first.name : null;
            },
          ) ??
          'Loading...';
      return _buildCard(context, ref, name);
    }

    // For non-owners, do a direct lookup by ID
    final workoutRepo = ref.watch(workoutTemplateRepositoryProvider);
    return FutureBuilder(
      future: workoutRepo.getById(workout.workoutTemplateId),
      builder: (context, snapshot) {
        final name = snapshot.data?.name ?? 'Loading...';
        return _buildCard(context, ref, name);
      },
    );
  }

  Widget _buildCard(BuildContext context, WidgetRef ref, String name) {
    return Card(
      child: ListTile(
        title: Text(name),
        subtitle: Text('v${workout.workoutTemplateVersion}'),
        trailing: isOwner
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.event, size: 20),
                    tooltip: 'Change day',
                    onPressed: onEditDay,
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: 'Remove',
                    onPressed: onRemove,
                  ),
                ],
              )
            : null,
      ),
    );
  }
}

/// Human-readable label for a program day offset (0-based). Day 1 is the
/// program start date, so offset N renders as "Day N+1".
String dayLabel(int offset) => 'Day ${offset + 1}';

/// Dialog for generating a recurring set of day offsets for a workout.
class _RecurrenceGeneratorDialog extends StatefulWidget {
  const _RecurrenceGeneratorDialog();

  @override
  State<_RecurrenceGeneratorDialog> createState() =>
      _RecurrenceGeneratorDialogState();
}

class _RecurrenceGeneratorDialogState
    extends State<_RecurrenceGeneratorDialog> {
  int _startWeek = 0;
  final Set<int> _weekdays = {0};
  int _weeks = 4;
  bool _custom = false;
  int _intervalDays = 2;

  List<int> _generate() {
    final startDayOffset = _startWeek * 7;
    final horizonDays = _weeks * 7 - 1;
    if (_custom) {
      return expandRecurrenceOffsets(
        startDayOffset: startDayOffset,
        pattern: RecurrencePattern.custom,
        horizonDays: horizonDays,
        intervalDays: _intervalDays,
      );
    }
    if (_weekdays.isEmpty) return const [];
    return expandRecurrenceOffsets(
      startDayOffset: startDayOffset,
      pattern: RecurrencePattern.weekly,
      horizonDays: horizonDays,
      daysOfWeek: _weekdays.map((d) => d + 1).toList()..sort(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Generate recurring'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text('Start: '),
                DropdownButton<int>(
                  value: _startWeek,
                  items: [
                    for (var w = 0; w < 26; w++)
                      DropdownMenuItem(value: w, child: Text('Week ${w + 1}')),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _startWeek = v);
                  },
                ),
                const SizedBox(width: 12),
                const Text('for '),
                DropdownButton<int>(
                  value: _weeks,
                  items: [
                    for (var w = 1; w <= 26; w++)
                      DropdownMenuItem(value: w, child: Text('$w wk')),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _weeks = v);
                  },
                ),
              ],
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Every N days'),
              value: _custom,
              onChanged: (v) => setState(() => _custom = v),
            ),
            if (_custom)
              Row(
                children: [
                  const Text('Every '),
                  DropdownButton<int>(
                    value: _intervalDays,
                    items: [
                      for (var d = 1; d <= 14; d++)
                        DropdownMenuItem(value: d, child: Text('$d')),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => _intervalDays = v);
                    },
                  ),
                  const Text(' days'),
                ],
              )
            else
              Wrap(
                spacing: 4,
                children: [
                  for (var d = 0; d < 7; d++)
                    FilterChip(
                      label: Text('D${d + 1}'),
                      selected: _weekdays.contains(d),
                      onSelected: (sel) => setState(() {
                        if (sel) {
                          _weekdays.add(d);
                        } else {
                          _weekdays.remove(d);
                        }
                      }),
                    ),
                ],
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_generate()),
          child: const Text('Generate'),
        ),
      ],
    );
  }
}
