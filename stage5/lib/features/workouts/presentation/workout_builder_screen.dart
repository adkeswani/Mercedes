import 'package:flutter/material.dart';
import 'package:stage5/features/workouts/domain/activity_recording_input.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:stage5/core/enums.dart';
import 'package:stage5/core/user_facing_error.dart';
import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/library/domain/library_metadata.dart';
import 'package:stage5/features/library/presentation/library_providers.dart';
import 'package:stage5/features/workouts/domain/workout_template.dart';
import 'package:stage5/features/workouts/presentation/exercise_picker.dart';
import 'package:stage5/features/workouts/presentation/workout_block_editors.dart';
import 'package:stage5/features/workouts/presentation/workout_delete_command.dart';
import 'package:stage5/features/workouts/presentation/workout_providers.dart';

/// Sentinel value for the "create a new folder" option in the folder dropdown.
const _kNewFolderSentinel = '__new_folder__';

/// Builder screen for creating/editing a workout template.
///
/// Collects header info (name, workout type) and manages a local draft
/// of exercise prescriptions. Changes are only persisted on Publish.
class WorkoutBuilderScreen extends ConsumerStatefulWidget {
  const WorkoutBuilderScreen({super.key, this.workoutId, this.copyFromId});

  final String? workoutId;

  /// When set, pre-populates the draft with exercises from this template.
  final String? copyFromId;

  bool get isEditing => workoutId != null;

  @override
  ConsumerState<WorkoutBuilderScreen> createState() =>
      _WorkoutBuilderScreenState();
}

class _WorkoutBuilderScreenState extends ConsumerState<WorkoutBuilderScreen> {
  final _nameController = TextEditingController();
  WorkoutType _workoutType = WorkoutType.fullBody;
  bool _isLoading = false;
  bool _didLoad = false;
  WorkoutTemplate? _loadedWorkout;
  String? _folderId;
  List<String> _existingTags = const [];

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    // Clear draft when entering the builder
    Future.microtask(() {
      ref.read(workoutDraftProvider.notifier).clear();
    });
  }

  Future<void> _loadExisting() async {
    if (_didLoad || !widget.isEditing) return;
    _didLoad = true;

    final repo = ref.read(workoutTemplateRepositoryProvider);
    final template = await repo.getById(widget.workoutId!);
    if (template == null || !mounted) return;

    _loadedWorkout = template;
    _nameController.text = template.name;
    setState(() {
      _workoutType = template.workoutType;
      _folderId = template.folderId;
      _existingTags = template.tags;
    });

    // If duplicating from another template, load its exercises
    final source = resolveLibraryEditorSource(
      targetTemplateId: widget.workoutId!,
      targetVersion: template.currentVersion,
      routeSourceTemplateId: widget.copyFromId,
      provenance: template.provenance,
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
        ref.read(workoutDraftProvider.notifier).load(version.blocks);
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
    final existing = ref.read(workoutTemplatesProvider).valueOrNull ?? [];
    if (existing.any((w) => w.name == name)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('A workout with that name already exists'),
          ),
        );
      }
      return;
    }

    final uid = ref.read(authStateProvider).value?.uid;
    if (uid == null) return;

    setState(() => _isLoading = true);
    try {
      final repo = ref.read(workoutTemplateRepositoryProvider);
      final id = await repo.create(
        name: name,
        workoutType: _workoutType,
        userId: uid,
        folderId: _folderId,
      );
      if (mounted) {
        // Replace the /workouts/new route with /workouts/:id
        context.pushReplacement('/workouts/$id');
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(userFacingError(e,
                  fallback:
                      'Could not create the workout. Please try again.'))),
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

    final repo = ref.read(workoutTemplateRepositoryProvider);
    await repo.update(
      id: widget.workoutId!,
      name: _nameController.text.trim(),
      workoutType: _workoutType,
      userId: uid,
    );
  }

  Future<void> _publish() async {
    final uid = ref.read(authStateProvider).value?.uid;
    if (uid == null) return;

    final blocks = ref.read(workoutDraftProvider);
    if (blocks.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add at least one exercise first')),
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      // Save header changes first
      await _saveHeader();

      final repo = ref.read(workoutTemplateRepositoryProvider);
      final version = await repo.publishVersion(
        templateId: widget.workoutId!,
        blocks: blocks,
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
                      'Could not publish the workout. Check the exercises and try again.'))),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _deleteWorkout() async {
    final result = await confirmAndDeleteWorkout(
      context: context,
      ref: ref,
      workoutId: widget.workoutId!,
      workoutName: _loadedWorkout?.name ?? _nameController.text,
    );
    if (result.deleted && mounted) {
      ref.invalidate(workoutTemplatesProvider);
      context.go('/workouts');
    }
  }

  Future<void> _addBlock() async {
    final type = await showBlockTypeMenu(context);
    if (type == null) return;
    if (type == WorkoutBlockType.standardExercise) {
      _addExercise();
      return;
    }
    if (!mounted) return;
    await openBlockCreationSheet(context: context, ref: ref, type: type);
  }

  void _addExercise() async {
    final result = await showExercisePicker(context, ref);
    if (result == null) return;

    final blocks = ref.read(workoutDraftProvider);
    final slotCount =
        blocks.fold<int>(0, (count, block) => count + block.slots.length);
    if (slotCount >= maxExercisePrescriptionsPerWorkoutVersion) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('A workout supports up to 50 exercises')),
        );
      }
      return;
    }
    final repo = ref.read(workoutTemplateRepositoryProvider);
    ref.read(workoutDraftProvider.notifier).addExercise(
          blockId: repo.generateWorkoutBlockId(),
          slot: ExerciseSlot(
            slotId: repo.generateExerciseSlotId(),
            exerciseId: result.id,
            exerciseVersion: result.version,
            exerciseName: result.name,
            sortOrder: 0,
            mode: ExerciseMode.reps,
            sets: 3,
            reps: 8,
          ),
        );
  }

  @override
  Widget build(BuildContext context) {
    // Load existing template on first build
    if (widget.isEditing && !_didLoad) {
      _loadExisting();
    }

    final blocks = ref.watch(workoutDraftProvider);
    final deletePending = widget.workoutId != null &&
        ref.watch(workoutDeleteControllerProvider).contains(widget.workoutId);

    // New template — show creation form
    if (!widget.isEditing) {
      return _buildCreationForm();
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Workout Builder'),
        actions: [
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Delete workout',
            onPressed: _isLoading || deletePending ? null : _deleteWorkout,
          ),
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
          // Header fields
          TextField(
            controller: _nameController,
            decoration: const InputDecoration(labelText: 'Workout Name'),
            textCapitalization: TextCapitalization.words,
            onChanged: (_) => _saveHeader(),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<WorkoutType>(
            value: _workoutType,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Workout Type'),
            items: WorkoutType.values.map((type) {
              return DropdownMenuItem(
                value: type,
                child: Text(type.label, overflow: TextOverflow.ellipsis),
              );
            }).toList(),
            onChanged: (value) {
              if (value != null) {
                setState(() => _workoutType = value);
                _saveHeader();
              }
            },
          ),
          const SizedBox(height: 12),
          _buildFolderSelector(),
          const SizedBox(height: 24),
          // Exercise list
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Exercises',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              TextButton.icon(
                onPressed: _addBlock,
                icon: const Icon(Icons.add),
                label: const Text('Add'),
              ),
            ],
          ),
          if (blocks.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 32),
              child: Center(
                child: Text('No exercises added yet'),
              ),
            )
          else
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: blocks.length,
              onReorder: (oldIndex, newIndex) {
                ref.read(workoutDraftProvider.notifier).reorder(
                      oldIndex,
                      newIndex,
                    );
              },
              itemBuilder: (context, index) {
                final block = blocks[index];
                return _WorkoutBlockCard(
                  key: ValueKey(block.blockId),
                  block: block,
                  index: index,
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _buildCreationForm() {
    return Scaffold(
      appBar: AppBar(title: const Text('New Workout')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(labelText: 'Workout Name'),
              textCapitalization: TextCapitalization.words,
              autofocus: true,
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<WorkoutType>(
              value: _workoutType,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Workout Type'),
              items: WorkoutType.values.map((type) {
                return DropdownMenuItem(
                  value: type,
                  child: Text(type.label, overflow: TextOverflow.ellipsis),
                );
              }).toList(),
              onChanged: (value) {
                if (value != null) setState(() => _workoutType = value);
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

  Widget _buildFolderSelector() {
    final folders = ref
            .watch(libraryFoldersProvider(LibraryItemType.workout))
            .valueOrNull ??
        const [];
    final value = folders.any((f) => f.id == _folderId) ? _folderId : null;
    return DropdownButtonFormField<String?>(
      key: ValueKey('folder-picker-$value'),
      initialValue: value,
      decoration: const InputDecoration(labelText: 'Folder'),
      items: [
        const DropdownMenuItem(value: null, child: Text('None')),
        for (final folder in folders)
          DropdownMenuItem(value: folder.id, child: Text(folder.name)),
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
          .read(libraryFolderRepositoryProvider(LibraryItemType.workout))
          .create(name: name.trim(), userId: uid);
    } else {
      targetFolderId = value;
    }

    if (widget.isEditing) {
      await ref.read(workoutTemplateRepositoryProvider).updateOrganization(
            id: widget.workoutId!,
            tags: _existingTags,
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
      builder: (dialogContext) => AlertDialog(
        title: const Text('New folder'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Folder name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('Create'),
          ),
        ],
      ),
    );
  }
}

/// Card for a single exercise in the builder's reorderable list.
class _WorkoutBlockCard extends ConsumerWidget {
  const _WorkoutBlockCard({
    required super.key,
    required this.block,
    required this.index,
  });

  final WorkoutBlock block;
  final int index;

  String get _prescriptionSummary {
    if (block is TimedIntervalBlock) {
      final interval = block as TimedIntervalBlock;
      return '${interval.rounds} rounds · ${interval.workSeconds}s work · '
          '${interval.restSeconds}s rest';
    }
    if (block is CircuitBlock) {
      final circuit = block as CircuitBlock;
      return '${circuit.rounds} rounds · ${circuit.slots.length} exercises';
    }
    if (block is ClimbingRouteBlock) {
      final route = block as ClimbingRouteBlock;
      return route.color.isEmpty
          ? 'Climbing Route · ${route.grade}'
          : '${route.grade} · ${route.color}';
    }
    if (block is ClimbingCircuitBlock) {
      final circuit = block as ClimbingCircuitBlock;
      return 'Climbing Circuit · ${circuit.rows.map((r) => r.isRest ? 'Rest ${r.restSeconds}s' : '${r.climbs} × ${r.grade}${r.maxAttemptsPerClimb == null ? '' : ' (max ${r.maxAttemptsPerClimb}/climb)'}${r.workSeconds == null ? '' : ' · ${r.workSeconds}s work'}${r.restSeconds == null ? '' : ' · ${r.restSeconds}s rest'}').join(' · ')}${block.videoUrl == null ? '' : ' · Historical drill video attached'}';
    }
    if (block is FreeClimbingBlock) {
      final free = block as FreeClimbingBlock;
      return '${block.notes ?? 'Optional grade results at completion'}'
          '${free.workSeconds == null ? '' : ' · ${free.workSeconds}s work'}'
          '${free.restSeconds == null ? '' : ' · ${free.restSeconds}s rest'}'
          '${block.videoUrl == null ? '' : ' · Drill video attached'}';
    }
    if (block is AmrapBlock) {
      final amrap = block as AmrapBlock;
      return 'AMRAP · ${amrap.timeCapSeconds}s time cap · '
          '${amrap.slots.length} exercises';
    }
    final exercise = (block as StandardExerciseBlock).exercise;
    final parts = <String>[];
    parts.add(exercise.mode.name);
    if (exercise.sets != null) parts.add('${exercise.sets} sets');
    if (exercise.reps != null) parts.add('${exercise.reps} reps');
    if (exercise.durationSeconds != null) {
      parts.add('${exercise.durationSeconds}s');
    }
    if (exercise.weight != null) parts.add('${exercise.weight} lb');
    return parts.join(' · ');
  }

  String get _titleText {
    if (block is FreeClimbingBlock) {
      final free = block as FreeClimbingBlock;
      return free.hasExercise
          ? free.exercise.exerciseName ?? 'Free Climbing'
          : 'Free Climbing';
    }
    if (block is ClimbingCircuitBlock) {
      final circuit = block as ClimbingCircuitBlock;
      if (!circuit.hasExercise) return 'Climbing Circuit';
      final exercise = circuit.exercise;
      return 'Climbing Circuit · ${exercise.exerciseName ?? 'Climbing exercise'}';
    }
    if (block is ClimbingRouteBlock) {
      final route = (block as ClimbingRouteBlock).route;
      return route.exerciseName ?? 'Climbing route';
    }
    if (block is StandardExerciseBlock) {
      final exercise = (block as StandardExerciseBlock).exercise;
      return exercise.exerciseName ?? 'Exercise';
    }
    final names =
        block.slots.map((slot) => slot.exerciseName ?? 'Exercise').join(', ');
    return names.isEmpty
        ? (block.title ??
            switch (block.type) {
              WorkoutBlockType.standardExercise => 'Standard Exercise',
              WorkoutBlockType.timedInterval => 'Timed Interval',
              WorkoutBlockType.circuit => 'Circuit',
              WorkoutBlockType.climbingRoute => 'Climbing Route',
              WorkoutBlockType.amrap => 'AMRAP',
              WorkoutBlockType.climbingCircuit => 'Climbing Circuit',
              WorkoutBlockType.freeClimbing => 'Free Climbing',
            })
        : names;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isStandard = block is StandardExerciseBlock;
    return Card(
      margin: const EdgeInsets.only(bottom: 24),
      child: ListTile(
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        leading: ReorderableDragStartListener(
          index: index,
          child: const Icon(Icons.drag_handle),
        ),
        title: Text(_titleText),
        subtitle: Text(_prescriptionSummary),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: const Icon(Icons.edit),
              tooltip: 'Edit prescription',
              onPressed: () => isStandard
                  ? _editPrescription(context, ref)
                  : _editTypedBlock(context, ref),
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Remove',
              onPressed: () {
                ref.read(workoutDraftProvider.notifier).removeAt(index);
              },
            ),
          ],
        ),
      ),
    );
  }

  void _editPrescription(BuildContext context, WidgetRef ref) {
    final exercise = (block as StandardExerciseBlock).exercise;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (context) => _PrescriptionEditor(
        prescription: exercise,
        onSave: (updated) {
          ref
              .read(workoutDraftProvider.notifier)
              .updateExerciseAt(index, updated);
          Navigator.of(context).pop();
        },
      ),
    );
  }

  Future<void> _editTypedBlock(BuildContext context, WidgetRef ref) async {
    await openBlockEditSheet(
      context: context,
      ref: ref,
      block: block,
      index: index,
    );
  }
}

/// Bottom sheet for editing exercise prescription details.
class _PrescriptionEditor extends StatefulWidget {
  const _PrescriptionEditor({
    required this.prescription,
    required this.onSave,
  });

  final ExercisePrescription prescription;
  final ValueChanged<ExercisePrescription> onSave;

  @override
  State<_PrescriptionEditor> createState() => _PrescriptionEditorState();
}

class _PrescriptionEditorState extends State<_PrescriptionEditor> {
  late ExerciseMode _mode;
  late TextEditingController _setsController;
  late TextEditingController _repsController;
  late TextEditingController _durationController;
  late TextEditingController _weightController;
  late TextEditingController _restController;
  late TextEditingController _notesController;

  @override
  void initState() {
    super.initState();
    _mode = widget.prescription.mode;
    _setsController = TextEditingController(
      text: widget.prescription.sets?.toString() ?? '',
    );
    _repsController = TextEditingController(
      text: widget.prescription.reps?.toString() ?? '',
    );
    _durationController = TextEditingController(
      text: widget.prescription.durationSeconds?.toString() ?? '',
    );
    _weightController = TextEditingController(
      text: widget.prescription.weight?.toString() ?? '',
    );
    _restController = TextEditingController(
      text: widget.prescription.restSeconds?.toString() ?? '',
    );
    _notesController = TextEditingController(
      text: widget.prescription.notes ?? '',
    );
  }

  @override
  void dispose() {
    _setsController.dispose();
    _repsController.dispose();
    _durationController.dispose();
    _weightController.dispose();
    _restController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  void _save() {
    for (final field in [
      (_setsController.text, 'Sets', 1),
      (_repsController.text, 'Reps', 1),
      (_weightController.text, 'Weight (lb)', 0),
    ]) {
      final error = activityIntegerError(field.$1,
          label: field.$2,
          minimum: field.$3,
          maximum: field.$2 == 'Sets' ? maxSetsPerExercise : null);
      if (error != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error)));
        return;
      }
    }
    widget.onSave(widget.prescription.copyWith(
      mode: _mode,
      sets: int.tryParse(_setsController.text),
      reps: int.tryParse(_repsController.text.trim()),
      durationSeconds: int.tryParse(_durationController.text),
      weight: int.tryParse(_weightController.text.trim()),
      clearSets: _setsController.text.trim().isEmpty,
      clearReps: _repsController.text.trim().isEmpty,
      clearWeight: _weightController.text.trim().isEmpty,
      restSeconds: int.tryParse(_restController.text),
      notes: _notesController.text.isEmpty ? null : _notesController.text,
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Edit Prescription',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<ExerciseMode>(
            value: _mode,
            decoration: const InputDecoration(labelText: 'Mode'),
            items: ExerciseMode.values.map((mode) {
              return DropdownMenuItem(value: mode, child: Text(mode.name));
            }).toList(),
            onChanged: (v) {
              if (v != null) setState(() => _mode = v);
            },
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _setsController,
                  decoration: const InputDecoration(labelText: 'Sets'),
                  keyboardType: TextInputType.number,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _repsController,
                  decoration: const InputDecoration(labelText: 'Reps'),
                  keyboardType: TextInputType.number,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _durationController,
                  decoration:
                      const InputDecoration(labelText: 'Duration (sec)'),
                  keyboardType: TextInputType.number,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _restController,
                  decoration: const InputDecoration(labelText: 'Rest (sec)'),
                  keyboardType: TextInputType.number,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _weightController,
            decoration: const InputDecoration(
              labelText: 'Weight (lb)',
            ),
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _notesController,
            decoration: const InputDecoration(labelText: 'Notes'),
            maxLines: 2,
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _save,
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}
