import 'dart:async';

import 'package:flutter/material.dart';
import 'package:stage5/features/workouts/domain/activity_recording_input.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:stage5/core/enums.dart';
import 'package:stage5/core/user_facing_error.dart';
import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/exercises/domain/exercise_template.dart';
import 'package:stage5/features/exercises/presentation/exercise_media_widgets.dart';
import 'package:stage5/features/exercises/presentation/exercise_note_widget.dart';
import 'package:stage5/features/exercises/presentation/exercise_providers.dart';
import 'package:stage5/features/workouts/data/workout_completion_draft_repository.dart';
import 'package:stage5/features/workouts/domain/workout_completion_draft.dart';
import 'package:stage5/features/workouts/domain/workout_instance.dart';
import 'package:stage5/features/workouts/domain/workout_template.dart';
import 'package:stage5/features/workouts/presentation/workout_instance_providers.dart';
import 'package:stage5/features/workouts/presentation/workout_providers.dart';
import 'package:stage5/features/workouts/presentation/workout_timer_widget.dart';
import 'package:stage5/features/workouts/domain/climbing_completion_input.dart';
import 'package:stage5/features/workouts/presentation/climbing_completion_card.dart';

/// Screen for recording a scheduled workout as the athlete performs it.
///
/// The athlete enters RPE (1-10), duration, optional notes,
/// and per-exercise actuals before marking the workout as completed.
class WorkoutCompletionScreen extends ConsumerStatefulWidget {
  const WorkoutCompletionScreen({required this.instanceId, super.key});

  static const listKey = ValueKey<String>('workout-completion-list');
  static const titleKey = ValueKey<String>('workout-recording-title');

  @visibleForTesting
  static void Function(Map<String, Object?> event)? diagnosticObserver;

  final String instanceId;

  @override
  ConsumerState<WorkoutCompletionScreen> createState() =>
      _WorkoutCompletionScreenState();
}

class _WorkoutCompletionScreenState
    extends ConsumerState<WorkoutCompletionScreen> with WidgetsBindingObserver {
  final _notesController = TextEditingController();
  final _scrollController = ScrollController();
  int _rpe = 5;
  int _durationMinutes = 45;
  bool _isLoading = false;
  WorkoutInstance? _instance;
  String _workoutName = 'Workout';
  bool _isAthlete = false;
  List<WorkoutBlock> _blocks = [];
  final Map<String, ExerciseActual> _actuals = {};
  final Map<String, Map<String, dynamic>> _slotInputs = {};
  final _sectionKeys = <String, GlobalKey>{};
  final _exerciseCardKeys = <String, GlobalKey<_ExerciseEntryCardState>>{};
  final _climbingCardKeys = <String, GlobalKey<ClimbingCompletionCardState>>{};
  bool _showInputErrors = false;
  _WorkoutLoadState _loadState = _WorkoutLoadState.loading;
  _DraftSaveState _saveState = _DraftSaveState.saved;
  Timer? _saveDebounce;
  final _pendingSaves = <Future<void>>{};
  int _revision = 0;
  int _draftEpoch = 0;
  bool _restoring = true;
  String? _recoveryMessage;
  String? _loadMessage;
  bool _hasVersionConflict = false;
  int _loadGeneration = 0;
  WorkoutCompletionDraftRepository? _draftRepository;
  String? _draftClientId;

  void _diagnoseEditor(String phase) {
    WorkoutCompletionScreen.diagnosticObserver?.call({
      'phase': phase,
      'editorId': identityHashCode(this),
      'workoutId': widget.instanceId,
      'revision': _revision,
      if (_draftClientId != null) 'clientId': _draftClientId,
      if (_draftRepository != null)
        'repositoryId': identityHashCode(_draftRepository!),
    });
  }

  @override
  void initState() {
    super.initState();
    _diagnoseEditor('editor-created');
    WidgetsBinding.instance.addObserver(this);
    _notesController.addListener(_scheduleSave);
    _loadInstance();
  }

  @override
  void didUpdateWidget(WorkoutCompletionScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.instanceId == widget.instanceId) return;
    _diagnoseEditor('editor-workout-changed');
    _saveDebounce?.cancel();
    _restoring = true;
    _notesController.clear();
    _rpe = 5;
    _durationMinutes = 45;
    _revision = 0;
    _draftEpoch = 0;
    _draftRepository = null;
    _draftClientId = null;
    _isLoading = false;
    _instance = null;
    _workoutName = 'Workout';
    _isAthlete = false;
    _blocks = [];
    _actuals.clear();
    _slotInputs.clear();
    _sectionKeys.clear();
    _exerciseCardKeys.clear();
    _climbingCardKeys.clear();
    _showInputErrors = false;
    _loadState = _WorkoutLoadState.loading;
    _saveState = _DraftSaveState.saved;
    _recoveryMessage = null;
    _loadMessage = null;
    _hasVersionConflict = false;
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    unawaited(_loadInstance());
  }

  @override
  void dispose() {
    _diagnoseEditor('editor-disposed');
    WidgetsBinding.instance.removeObserver(this);
    _saveDebounce?.cancel();
    _notesController.removeListener(_scheduleSave);
    _notesController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _saveDebounce?.cancel();
      unawaited(_saveDraft());
    }
  }

  Future<void> _loadInstance() async {
    final instanceId = widget.instanceId;
    final generation = ++_loadGeneration;
    try {
      final repo = ref.read(workoutInstanceRepositoryProvider);
      final instance = await repo.getById(instanceId);
      if (!mounted || generation != _loadGeneration) return;
      if (instance == null) {
        if (mounted) {
          setState(() => _loadState = _WorkoutLoadState.notFound);
        }
        return;
      }
      final uid = ref.read(authStateProvider).value?.uid;
      if (uid == null) {
        throw StateError('A signed-in user is required');
      }
      final isAthlete = uid == instance.athleteId;
      if (!isAthlete && !instance.isCompleted) {
        if (mounted) {
          setState(() {
            _instance = instance;
            _loadState = _WorkoutLoadState.unauthorized;
          });
        }
        return;
      }

      final workoutRepo = ref.read(workoutTemplateRepositoryProvider);
      final workout = await workoutRepo.getById(instance.workoutTemplateId);
      final workoutVersion = await workoutRepo.getVersion(
        instance.workoutTemplateId,
        instance.workoutTemplateVersion,
      );

      WorkoutDraftRestoreResult? restore;
      WorkoutCompletionDraftRepository? draftRepository;
      String? currentClientId;
      if (isAthlete && instance.isScheduled) {
        final clientId = ref.read(workoutDraftClientIdProvider);
        final repository = ref.read(workoutCompletionDraftRepositoryProvider);
        currentClientId = clientId;
        draftRepository = repository;
        restore = await repository.load(
          instanceId: instance.id,
          athleteId: uid,
          currentClientId: clientId,
        );
      }
      if (!mounted ||
          generation != _loadGeneration ||
          widget.instanceId != instance.id ||
          ref.read(authStateProvider).valueOrNull?.uid != uid) {
        return;
      }
      final restoredDraft = restore?.draft;
      if (restoredDraft != null) {
        verifyWorkoutVersion(
          instance: {
            'workoutTemplateId': instance.workoutTemplateId,
            'workoutTemplateVersion': instance.workoutTemplateVersion,
          },
          templateId: restoredDraft.workoutTemplateId,
          version: restoredDraft.workoutTemplateVersion,
        );
      }
      setState(() {
        _hasVersionConflict = false;
        _instance = instance;
        _workoutName = workout?.name ?? 'Workout';
        _blocks = workoutVersion?.blocks ?? [];
        _isAthlete = isAthlete;
        // A loaded draft's revision, client, and repository are one session.
        _draftRepository = draftRepository;
        _draftClientId = currentClientId;
        final draft = restore?.draft;
        _draftEpoch = draft?.draftEpoch ?? restore?.draftEpoch ?? 0;
        _actuals.addAll(instance.actualsBySlot);
        _restoreClimbingInputs(draft);
        if (draft != null) {
          _rpe = draft.rpe;
          _durationMinutes = draft.durationMinutes;
          _notesController.text = draft.athleteNotes ?? '';
          _revision = draft.revision;
          _recoveryMessage = restore?.message;
        } else if (instance.isCompleted) {
          _rpe = instance.rpe ?? 5;
          _durationMinutes = instance.durationMinutes ?? 45;
          _notesController.text = instance.athleteNotes ?? '';
        } else if (restore?.message != null) {
          _recoveryMessage = restore!.message;
        }
        if (restore?.deviceOnly == true) {
          _saveState = _DraftSaveState.offline;
        }
        _loadState = _WorkoutLoadState.ready;
        _restoring = false;
      });
    } catch (error) {
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _loadState = _WorkoutLoadState.error;
          _loadMessage = _workoutError(error,
              fallback: 'Check your connection and try again.');
          _hasVersionConflict = error is WorkoutVersionChanged;
          _restoring = false;
        });
      }
    }
  }

  void _scheduleSave() {
    if (_restoring ||
        !_isAthlete ||
        _instance?.isScheduled != true ||
        ref.read(authStateProvider).valueOrNull?.uid != _instance?.athleteId ||
        _isLoading) {
      return;
    }
    _saveDebounce?.cancel();
    setState(() => _saveState = _DraftSaveState.saving);
    _saveDebounce = Timer(const Duration(milliseconds: 700), _saveDraft);
  }

  void _restoreClimbingInputs(WorkoutCompletionDraft? draft) {
    _exerciseCardKeys.clear();
    _climbingCardKeys.clear();
    final inputs = <String, Map<String, dynamic>>{};
    for (final block in _blocks) {
      if (block is ClimbingCircuitBlock || block is FreeClimbingBlock) {
        final slotId = block.slots.single.slotId;
        final input = draft?.slotInputs[slotId] ?? initialClimbingInput(block);
        validateClimbingInputForBlock(block, input);
        inputs[slotId] = climbingInputForStorage(input);
      } else {
        for (final slot in block.slots) {
          final input = draft?.slotInputs[slot.slotId];
          if (input != null) validateActivityInputSetCount(input);
          inputs[slot.slotId] =
              input ?? initialActivityInput(block, slot, _actuals[slot.slotId]);
        }
      }
    }
    _slotInputs
      ..clear()
      ..addAll(inputs);
  }

  Future<void> _saveDraft() async {
    final save = _performSaveDraft();
    _pendingSaves.add(save);
    try {
      await save;
    } finally {
      _pendingSaves.remove(save);
    }
  }

  Future<void> _performSaveDraft() async {
    final generation = _loadGeneration;
    final instance = _instance;
    final athleteId = ref.read(authStateProvider).value?.uid;
    final repository = _draftRepository;
    final clientId = _draftClientId;
    if (instance == null ||
        _restoring ||
        _loadState != _WorkoutLoadState.ready ||
        athleteId == null ||
        athleteId != instance.athleteId ||
        repository == null ||
        clientId == null ||
        !instance.isScheduled ||
        !_isAthlete ||
        _isLoading) {
      return;
    }
    final revision = ++_revision;
    _diagnoseEditor('editor-save');
    final route = '/athlete/workouts/${instance.id}';
    try {
      final draft = WorkoutCompletionDraft(
        instanceId: instance.id,
        athleteId: athleteId,
        rpe: _rpe,
        durationMinutes: _durationMinutes,
        athleteNotes: _notesController.text.trim().isEmpty
            ? null
            : _notesController.text.trim(),
        revision: revision,
        draftEpoch: _draftEpoch,
        clientId: clientId,
        updatedAt: DateTime.now().toUtc(),
        sourceRoute: route,
        workoutTemplateId: instance.workoutTemplateId,
        workoutTemplateVersion: instance.workoutTemplateVersion,
        slotInputs: {
          for (final entry in _slotInputs.entries)
            entry.key: entry.value.containsKey('climbingType')
                ? climbingInputForStorage(entry.value)
                : entry.value,
        },
      );
      final result = await repository.save(draft);
      if (mounted) {
        ref.invalidate(workoutHasSavedDraftProvider(instance.id));
      }
      if (!mounted ||
          generation != _loadGeneration ||
          widget.instanceId != instance.id ||
          ref.read(authStateProvider).valueOrNull?.uid != athleteId ||
          revision != _revision ||
          _isLoading) {
        return;
      }
      setState(() {
        switch (result.status) {
          case WorkoutDraftSaveStatus.saved:
            _saveState = _DraftSaveState.saved;
            final authoritative = result.authoritativeDraft;
            if (authoritative != null &&
                authoritative.clientId == draft.clientId &&
                compareWorkoutDrafts(authoritative, draft) > 0) {
              _restoreClimbingInputs(authoritative);
              _restoring = true;
              _revision = authoritative.revision;
              _rpe = authoritative.rpe;
              _durationMinutes = authoritative.durationMinutes;
              _notesController.text = authoritative.athleteNotes ?? '';
              _restoring = false;
              _recoveryMessage = 'Restored saved workout progress.';
            }
          case WorkoutDraftSaveStatus.offline:
            _saveState = _DraftSaveState.offline;
          case WorkoutDraftSaveStatus.conflict:
            _saveState = _DraftSaveState.conflict;
            final authoritative = result.authoritativeDraft;
            if (authoritative != null) {
              _restoreClimbingInputs(authoritative);
              _restoring = true;
              _revision = authoritative.revision;
              _rpe = authoritative.rpe;
              _durationMinutes = authoritative.durationMinutes;
              _notesController.text = authoritative.athleteNotes ?? '';
              _restoring = false;
              _recoveryMessage =
                  'Another tab saved newer progress. That progress was restored.';
            }
        }
      });
    } catch (error) {
      if (mounted &&
          generation == _loadGeneration &&
          widget.instanceId == instance.id &&
          revision == _revision &&
          !_isLoading) {
        setState(() {
          _saveState = _DraftSaveState.failed;
          _hasVersionConflict = error is WorkoutVersionChanged;
          _recoveryMessage = _workoutError(error,
              fallback: 'Progress could not be saved. Please try again.');
        });
      }
    }
  }

  void _onActualChanged(ExerciseActual actual) {
    _actuals[actual.slotId] = actual;
  }

  Future<void> _discardProgress() async {
    final instance = _instance;
    final repository = _draftRepository;
    final generation = _loadGeneration;
    if (_isLoading || instance == null || repository == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard workout progress?'),
        content:
            const Text('Clear all recorded results and notes for this workout? '
                'The workout will stay scheduled so you can start again.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || generation != _loadGeneration) return;
    _saveDebounce?.cancel();
    setState(() => _isLoading = true);
    try {
      await Future.wait(_pendingSaves.toList());
      if (!mounted || generation != _loadGeneration) return;
      final athleteId = ref.read(authStateProvider).valueOrNull?.uid;
      if (athleteId != instance.athleteId) {
        throw StateError('A signed-in athlete is required');
      }
      await repository.discard(
        instanceId: instance.id,
        athleteId: instance.athleteId,
        expectedRevision: _revision,
        expectedEpoch: _draftEpoch,
      );
      if (!mounted ||
          generation != _loadGeneration ||
          ref.read(authStateProvider).valueOrNull?.uid != athleteId) return;
      ref.invalidate(workoutHasSavedDraftProvider(instance.id));
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Workout progress discarded.')),
      );
      if (context.canPop()) {
        context.pop();
      } else {
        context.go('/athlete/today');
      }
    } catch (error) {
      if (mounted && generation == _loadGeneration) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(userFacingError(error,
                  fallback: 'Could not discard progress. '
                      'Reopen the workout to check for newer progress, '
                      'then try again.'))),
        );
      }
    } finally {
      if (mounted && generation == _loadGeneration) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _complete() async {
    final generation = _loadGeneration;
    final instanceId = widget.instanceId;
    final draftRepository = _draftRepository;
    final actuals = <ExerciseActual>[];
    String? invalidSlot;
    for (final block in _blocks) {
      for (final slot in block.slots) {
        try {
          actuals.add(
            block is ClimbingCircuitBlock || block is FreeClimbingBlock
                ? climbingActualFromInput(block, _slotInputs[slot.slotId]!)
                : activityActualFromInput(
                    block, slot, _slotInputs[slot.slotId] ?? {}),
          );
        } on FormatException {
          invalidSlot ??= slot.slotId;
        } on ArgumentError {
          invalidSlot ??= slot.slotId;
        }
      }
    }
    if (invalidSlot != null) {
      setState(() => _showInputErrors = true);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Check highlighted fields.',
            key: Key('workout-completion-error')),
      ));
      await _revealInvalidInput(invalidSlot, generation);
      return;
    }
    _saveDebounce?.cancel();
    setState(() => _isLoading = true);
    try {
      final repo = ref.read(workoutInstanceRepositoryProvider);
      final athleteId = ref.read(authStateProvider).value?.uid;
      if (athleteId == null ||
          athleteId != _instance?.athleteId ||
          draftRepository == null) {
        throw StateError('A signed-in athlete is required');
      }
      await repo.completeWorkout(
        instanceId: instanceId,
        athleteId: athleteId,
        expectedWorkoutTemplateId: _instance!.workoutTemplateId,
        expectedWorkoutTemplateVersion: _instance!.workoutTemplateVersion,
        rpe: _rpe,
        durationMinutes: _durationMinutes,
        actuals: actuals,
        athleteNotes: _notesController.text.trim().isEmpty
            ? null
            : _notesController.text.trim(),
      );
      if (!mounted ||
          generation != _loadGeneration ||
          ref.read(authStateProvider).valueOrNull?.uid != athleteId) {
        return;
      }
      await draftRepository.clearLocalAfterCompletion(
        instanceId: instanceId,
        athleteId: athleteId,
      );

      if (mounted && generation == _loadGeneration) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Workout completed! 💪')),
        );
        if (context.canPop()) {
          context.pop();
        } else {
          context.go('/athlete/today');
        }
      }
    } catch (e) {
      if (mounted && generation == _loadGeneration) {
        if (e is WorkoutVersionChanged) {
          setState(() {
            _hasVersionConflict = true;
            _recoveryMessage = _workoutError(e,
                fallback: 'This workout has changed. Please reopen it.');
          });
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(
                  _workoutError(e,
                      fallback:
                          'Could not complete the workout. Check your recorded results and try again.'),
                  key: const Key('workout-completion-error'))),
        );
      }
    } finally {
      if (mounted && generation == _loadGeneration) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _revealInvalidInput(String slotId, int generation) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await WidgetsBinding.instance.endOfFrame;
    final key = _sectionKeys[slotId]!;
    // Unvisited exercises are lazy list children. Build them before revealing
    // the exact field; validation itself always reads every raw draft input.
    if (key.currentContext == null) {
      _scrollController.jumpTo(0);
      await WidgetsBinding.instance.endOfFrame;
    }
    while (mounted &&
        generation == _loadGeneration &&
        key.currentContext == null) {
      final position = _scrollController.position;
      if (position.pixels >= position.maxScrollExtent) return;
      _scrollController.jumpTo(
          (position.pixels + position.viewportDimension * .8)
              .clamp(position.minScrollExtent, position.maxScrollExtent));
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!mounted || generation != _loadGeneration) return;
    final sectionContext = key.currentContext;
    if (sectionContext == null) return;
    await Scrollable.ensureVisible(sectionContext,
        duration: const Duration(milliseconds: 200));
    if (!mounted || generation != _loadGeneration) return;
    await _exerciseCardKeys[slotId]?.currentState?.revealFirstError();
    await _climbingCardKeys[slotId]?.currentState?.revealFirstError();
  }

  @override
  Widget build(BuildContext context) {
    if (_loadState != _WorkoutLoadState.ready) {
      return _buildLoadState();
    }

    final instance = _instance!;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          key: WorkoutCompletionScreen.titleKey,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_workoutName, maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(instance.scheduledDate,
                style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
      body: LayoutBuilder(builder: (context, constraints) {
        final showExerciseNumbers =
            constraints.maxWidth < 600 && _isAthlete && instance.isScheduled;
        final list = ListView(
          key: WorkoutCompletionScreen.listKey,
          controller: _scrollController,
          padding: const EdgeInsets.all(16),
          children: [
            // Workout info
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      instance.workoutType.label.toUpperCase(),
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                            color: Theme.of(context).colorScheme.primary,
                          ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Scheduled: ${instance.scheduledDate}',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 24),

            // Exercises with media, instructions, and recorded actuals
            if (_blocks.isNotEmpty) ...[
              Text(
                'Exercises',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 16),
              ..._buildExerciseSections(instance, showExerciseNumbers),
              const SizedBox(height: 24),
            ] else
              const SizedBox(height: 24),

            // RPE slider
            if (_isAthlete && !instance.isCompleted) ...[
              if (_recoveryMessage != null) ...[
                MaterialBanner(
                  content: Text(_recoveryMessage!),
                  actions: [
                    if (_hasVersionConflict)
                      TextButton(
                        onPressed: _discardChangedDraft,
                        child: const Text('Discard device progress'),
                      ),
                    TextButton(
                      onPressed: () => setState(() => _recoveryMessage = null),
                      child: const Text('Dismiss'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              _DraftSaveStatus(
                state: _saveState,
                onRetry:
                    _saveState == _DraftSaveState.failed ? _saveDraft : null,
              ),
              const SizedBox(height: 16),
              Text(
                'Rate of Perceived Exertion (RPE)',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Text(
                    '$_rpe',
                    style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: _rpeColor(_rpe),
                        ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Slider(
                      value: _rpe.toDouble(),
                      min: 1,
                      max: 10,
                      divisions: 9,
                      label: '$_rpe',
                      onChanged: (value) {
                        setState(() => _rpe = value.round());
                        _scheduleSave();
                      },
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('1 (Easy)',
                      style: Theme.of(context).textTheme.bodySmall),
                  Text('10 (Max)',
                      style: Theme.of(context).textTheme.bodySmall),
                ],
              ),

              const SizedBox(height: 24),

              // Duration
              Text(
                'Duration (minutes)',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.remove_circle_outline),
                    onPressed: _durationMinutes > 5
                        ? () {
                            setState(() => _durationMinutes -= 5);
                            _scheduleSave();
                          }
                        : null,
                  ),
                  Text(
                    '$_durationMinutes min',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  IconButton(
                    icon: const Icon(Icons.add_circle_outline),
                    onPressed: () {
                      setState(() => _durationMinutes += 5);
                      _scheduleSave();
                    },
                  ),
                ],
              ),

              const SizedBox(height: 24),

              // Notes
              Text(
                'Notes (optional)',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _notesController,
                decoration: const InputDecoration(
                  hintText: 'How did it go?',
                  border: OutlineInputBorder(),
                ),
                maxLines: 3,
              ),

              const SizedBox(height: 32),

              // Complete button
              FilledButton.icon(
                onPressed: _isLoading ? null : _complete,
                icon: _isLoading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check_circle),
                label: const Text('Mark as Completed'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _isLoading ? null : _discardProgress,
                icon: const Icon(Icons.delete_outline),
                label: const Text('Discard progress'),
              ),
            ] else if (instance.isCompleted) ...[
              // Read-only view for owner
              Text(
                'Completion Details',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            'RPE: ',
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                          Text(
                            '${instance.rpe ?? '-'}',
                            style:
                                Theme.of(context).textTheme.bodyLarge?.copyWith(
                                      fontWeight: FontWeight.bold,
                                      color: _rpeColor(instance.rpe ?? 5),
                                    ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Duration: ${instance.durationMinutes ?? '-'} min',
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                      if (instance.athleteNotes != null &&
                          instance.athleteNotes!.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Athlete notes: ${instance.athleteNotes}',
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ] else ...[
              // Owner viewing a scheduled workout — no actions
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    'This workout is scheduled for the athlete. '
                    'Only the athlete can complete it.',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
              ),
            ],
          ],
        );
        return AbsorbPointer(absorbing: _isLoading, child: list);
      }),
    );
  }

  List<Widget> _buildExerciseSections(
      WorkoutInstance instance, bool showExerciseNumbers) {
    final total =
        _blocks.fold<int>(0, (count, block) => count + block.slots.length);
    var index = 0;
    return [
      for (final block in _blocks)
        for (final slot in block.slots)
          _buildExerciseSection(
            instance: instance,
            block: block,
            slot: slot,
            index: index++,
            total: total,
            showExerciseNumbers: showExerciseNumbers,
          ),
    ];
  }

  Widget _buildExerciseSection({
    required WorkoutInstance instance,
    required WorkoutBlock block,
    required ExercisePrescription slot,
    required int index,
    required int total,
    required bool showExerciseNumbers,
  }) {
    final summary = _blockSummary(block);
    return KeyedSubtree(
      key: _sectionKeys.putIfAbsent(slot.slotId, GlobalKey.new),
      child: Column(
        key: ValueKey('exercise-section-${slot.slotId}'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showExerciseNumbers) ...[
            Text('Exercise ${index + 1} of $total',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
          ],
          if (summary != null &&
              (showExerciseNumbers || slot == block.slots.first)) ...[
            Text(summary,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: Theme.of(context).colorScheme.primary,
                    )),
            const SizedBox(height: 8),
          ],
          if (block is ClimbingCircuitBlock || block is FreeClimbingBlock)
            ClimbingCompletionCard(
              key: _climbingCardKeys.putIfAbsent(
                  slot.slotId, GlobalKey<ClimbingCompletionCardState>.new),
              block: block,
              recordingEnabled: _isAthlete && !instance.isCompleted,
              showInputErrors: _showInputErrors,
              initialInput: _slotInputs[slot.slotId],
              actual: instance.actualsBySlot[slot.slotId],
              exerciseContent:
                  ((block is ClimbingCircuitBlock && block.hasExercise) ||
                          (block is FreeClimbingBlock && block.hasExercise))
                      ? _ClimbingExerciseContent(slot: block.slots.single)
                      : null,
              onChanged: (input) {
                _slotInputs[slot.slotId] = input;
                _scheduleSave();
              },
            )
          else
            KeyedSubtree(
              key: ValueKey(slot.slotId),
              child: _ExerciseEntryCard(
                key: _exerciseCardKeys.putIfAbsent(
                    slot.slotId, GlobalKey<_ExerciseEntryCardState>.new),
                slot: slot,
                block: block,
                isAthlete: _isAthlete,
                recordingEnabled: _isAthlete && !instance.isCompleted,
                showInputErrors: _showInputErrors,
                onActualChanged: _onActualChanged,
                initialActual: _actuals[slot.slotId],
                initialInput: _slotInputs[slot.slotId],
                onInputChanged: (input) {
                  _slotInputs[slot.slotId] = input;
                  _scheduleSave();
                },
              ),
            ),
          if (block is ClimbingRouteBlock && block.notes?.isNotEmpty == true)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(block.notes!),
            ),
          if (index + 1 < total)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 32),
              child: Divider(
                key: ValueKey('exercise-separator-${slot.slotId}'),
                height: 3,
                thickness: 3,
                color: Theme.of(context).colorScheme.outline,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildLoadState() {
    final (icon, title, detail) = switch (_loadState) {
      _WorkoutLoadState.loading => (
          null,
          'Loading workout',
          'Restoring your workout and saved progress...',
        ),
      _WorkoutLoadState.notFound => (
          Icons.search_off,
          'Workout not found',
          'This workout may have been removed or the link is invalid.',
        ),
      _WorkoutLoadState.unauthorized => (
          Icons.lock_outline,
          'Workout unavailable',
          'Only the assigned athlete can open this in-progress workout.',
        ),
      _WorkoutLoadState.error => (
          Icons.error_outline,
          'Could not load workout',
          _loadMessage ?? 'Check your connection and try again.',
        ),
      _WorkoutLoadState.ready => (null, '', ''),
    };
    return Scaffold(
      appBar: AppBar(title: const Text('Workout')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_loadState == _WorkoutLoadState.loading)
                const CircularProgressIndicator()
              else
                Icon(icon, size: 48),
              const SizedBox(height: 16),
              Text(title, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(detail, textAlign: TextAlign.center),
              if (_loadState == _WorkoutLoadState.error) ...[
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () {
                    setState(() => _loadState = _WorkoutLoadState.loading);
                    _loadInstance();
                  },
                  child: const Text('Retry'),
                ),
                if (_hasVersionConflict)
                  TextButton(
                    onPressed: _discardChangedDraft,
                    child: const Text('Discard device progress'),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _discardChangedDraft() async {
    final instanceId = widget.instanceId;
    final athleteId = ref.read(authStateProvider).valueOrNull?.uid;
    if (athleteId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sign in to discard device progress.')),
      );
      return;
    }
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard device progress?'),
        content: const Text(
          'This removes only the progress saved on this device for the old '
          'workout. You can then open the updated workout. '
          'Progress saved to your account is kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (discard != true || !mounted || widget.instanceId != instanceId) return;
    try {
      if (ref.read(authStateProvider).valueOrNull?.uid != athleteId) {
        throw StateError(
            'The signed-in athlete changed; device progress was kept');
      }
      await ref.read(workoutCompletionDraftRepositoryProvider).clearLocal(
            instanceId: instanceId,
            athleteId: athleteId,
          );
      if (!mounted || widget.instanceId != instanceId) return;
      ref.invalidate(workoutHasSavedDraftProvider(instanceId));
      _saveDebounce?.cancel();
      setState(() {
        _restoring = true;
        _notesController.clear();
        _actuals.clear();
        _slotInputs.clear();
        _rpe = 5;
        _durationMinutes = 45;
        _revision = 0;
        _recoveryMessage = null;
        _hasVersionConflict = false;
        _loadState = _WorkoutLoadState.loading;
      });
      await _loadInstance();
    } catch (error) {
      if (mounted && widget.instanceId == instanceId) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(userFacingError(error,
                  fallback:
                      'Could not discard device progress. Please try again.'))),
        );
      }
    }
  }

  Color _rpeColor(int rpe) {
    if (rpe <= 3) {
      return Colors.green;
    }
    if (rpe <= 6) {
      return Colors.orange;
    }
    return Colors.red;
  }

  /// Block-level summary shown above a block's exercise card(s): the
  /// climbing route's grade/color, or an interval/circuit's rounds and
  /// timing. Returns null for a plain standard exercise block, since its
  /// card already shows the prescription summary.
  String? _blockSummary(WorkoutBlock block) {
    return switch (block) {
      ClimbingRouteBlock(:final grade, :final color, :final targetAttempts) =>
        'Climbing route · Grade $grade${color.isEmpty ? '' : ' · $color'}'
            '${targetAttempts != null ? ' · Target $targetAttempts attempts' : ''}',
      TimedIntervalBlock(
        :final rounds,
        :final workSeconds,
        :final restSeconds
      ) =>
        '$rounds rounds · ${workSeconds}s work / ${restSeconds}s rest',
      CircuitBlock(:final rounds, :final restBetweenRoundsSeconds) =>
        '$rounds rounds · ${restBetweenRoundsSeconds}s rest between rounds',
      AmrapBlock(:final timeCapSeconds) =>
        'AMRAP · ${timeCapSeconds}s time cap',
      StandardExerciseBlock() => null,
      ClimbingCircuitBlock() || FreeClimbingBlock() => null,
    };
  }
}

String _workoutError(Object error, {required String fallback}) {
  if (error is WorkoutVersionChanged) {
    fallback =
        'This workout has changed. Progress saved on this device is kept. '
        'Discard device progress to open the updated workout.';
  } else if (error is FormatException &&
      error.message ==
          'An exercise supports at most 50 sets. Ask the trainer to reduce the '
              'prescription to 50 or fewer total sets (including circuit rounds), '
              'or correct the saved set rows.') {
    fallback = 'An exercise can have up to 50 sets. Ask the trainer to reduce '
        'the total number of sets (including circuit rounds), '
        'or correct your recorded sets.';
  } else if (error is ArgumentError &&
      error.message ==
          'Verify the legacy aggregate and confirm the recorded sets.') {
    fallback = 'Enter and confirm the sets you completed before finishing.';
  } else if (error is ArgumentError &&
      error.message is String &&
      (error.message as String)
          .startsWith('Enter a positive whole number of attempts for ')) {
    fallback = 'Enter a positive whole number of attempts for each climb.';
  } else if (error is FormatException &&
      RegExp(r'^(Set reps|Set weight \(lb\)|Sets|Reps|Weight \(lb\)|Duration|Rounds|Attempts) must be a whole number of [01] or more\.$')
          .hasMatch(error.message)) {
    fallback = 'Enter a whole number for each recorded result. '
        'Reps must be at least 1; weight, duration and rounds can be 0.';
  } else if (error is StateError &&
      error.message == 'session storage unavailable') {
    fallback = 'Could not access saved progress on this device. '
        'Allow this site to save data, then try again.';
  }
  return userFacingError(error, fallback: fallback);
}

/// Human-readable summary of a slot's prescribed sets/reps/duration/weight.
String _prescriptionSummary(ExerciseSlot exercise) {
  final parts = <String>[];
  parts.add(exercise.mode.name);
  if (exercise.sets != null) {
    parts.add('${exercise.sets} sets');
  }
  if (exercise.reps != null) {
    parts.add('${exercise.reps} reps');
  }
  if (exercise.durationSeconds != null) {
    parts.add('${exercise.durationSeconds}s');
  }
  if (exercise.weight != null) {
    parts.add('${exercise.weight} lb');
  }
  return parts.join(' · ');
}

enum _WorkoutLoadState { loading, ready, notFound, unauthorized, error }

enum _DraftSaveState { saving, saved, offline, failed, conflict }

class _DraftSaveStatus extends StatelessWidget {
  const _DraftSaveStatus({required this.state, this.onRetry});

  final _DraftSaveState state;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final (icon, label, color) = switch (state) {
      _DraftSaveState.saving => (
          Icons.sync,
          'Saving...',
          Theme.of(context).colorScheme.primary,
        ),
      _DraftSaveState.saved => (
          Icons.cloud_done_outlined,
          'Saved',
          Colors.green,
        ),
      _DraftSaveState.offline => (
          Icons.cloud_off_outlined,
          'Offline — saved on this device',
          Colors.orange,
        ),
      _DraftSaveState.failed => (
          Icons.error_outline,
          'Save failed',
          Theme.of(context).colorScheme.error,
        ),
      _DraftSaveState.conflict => (
          Icons.merge_type,
          'Newer progress restored',
          Colors.orange,
        ),
    };
    return Row(
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 8),
        Text(label, style: TextStyle(color: color)),
        if (onRetry != null) ...[
          const Spacer(),
          TextButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      ],
    );
  }
}

/// A collapsible card for one prescribed exercise shown while completing a
/// workout. Defaults to expanded, showing the exercise's video, description,
/// and instructions inline, plus mode-aware fields for recording what the
/// athlete actually did (reps/sets/weight, duration, or climbing attempts and
/// send status, depending on the block type).
class _ExerciseEntryCard extends ConsumerStatefulWidget {
  const _ExerciseEntryCard({
    required this.slot,
    required this.block,
    required this.isAthlete,
    required this.recordingEnabled,
    required this.onActualChanged,
    required this.onInputChanged,
    required this.showInputErrors,
    this.initialActual,
    this.initialInput,
    super.key,
  });

  final ExerciseSlot slot;
  final WorkoutBlock block;
  final bool isAthlete;

  /// Whether to show actual-recording inputs (the athlete is completing a
  /// still-scheduled workout) rather than a read-only view.
  final bool recordingEnabled;
  final ValueChanged<ExerciseActual> onActualChanged;
  final ExerciseActual? initialActual;
  final Map<String, dynamic>? initialInput;
  final ValueChanged<Map<String, dynamic>> onInputChanged;
  final bool showInputErrors;

  @override
  ConsumerState<_ExerciseEntryCard> createState() => _ExerciseEntryCardState();
}

class _ExerciseEntryCardState extends ConsumerState<_ExerciseEntryCard>
    with AutomaticKeepAliveClientMixin {
  bool _expanded = true;
  final _setControllers = <(TextEditingController, TextEditingController)>[];
  bool _legacyDraft = false;
  late final TextEditingController _durationController;
  late final TextEditingController _attemptsController;
  late final TextEditingController _roundsController;
  bool _sent = false;
  int? _restElapsedSeconds;
  int? _workTimerTargetSeconds;
  int? _restTimerTargetSeconds;
  final _fieldKeys = <TextEditingController, GlobalKey>{};
  final _setListErrorKey = GlobalKey();
  GlobalKey? _firstInvalidField;

  Future<void> revealFirstError() async {
    setState(() => _expanded = true);
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    final fieldContext = _firstInvalidField?.currentContext;
    if (fieldContext != null) {
      await Scrollable.ensureVisible(fieldContext,
          alignment: .2, duration: const Duration(milliseconds: 200));
    }
  }

  Widget _numberInput(TextEditingController controller, String label,
      {Key? key, bool requiredValue = false, int? maximum}) {
    final text = controller.text.trim();
    final invalid = widget.showInputErrors &&
        activityIntegerError(text,
                label: label,
                minimum: 0,
                maximum: maximum,
                requiredValue: requiredValue) !=
            null;
    final fieldKey = _fieldKeys.putIfAbsent(controller, GlobalKey.new);
    if (invalid) _firstInvalidField ??= fieldKey;
    final value = int.tryParse(text);
    final error = !invalid
        ? null
        : text.isEmpty
            ? 'Enter ${label.toLowerCase()}'
            : value != null && value < 0
                ? 'Use 0 or more'
                : maximum != null && value != null && value > maximum
                    ? 'Use at most 15 digits'
                    : 'Use a whole number';
    return SizedBox(
      key: fieldKey,
      child: TextField(
        key: key,
        controller: controller,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          isDense: true,
          errorText: error,
          errorMaxLines: 2,
        ),
        onChanged: (_) {
          setState(() {});
          _emitActual();
        },
      ),
    );
  }

  @override
  bool get wantKeepAlive => widget.recordingEnabled;

  bool get _isClimbing => widget.block is ClimbingRouteBlock;
  bool get _isAmrap =>
      widget.block is AmrapBlock || widget.slot.mode == ExerciseMode.amrap;
  bool get _isTimed =>
      widget.block is TimedIntervalBlock ||
      widget.slot.mode == ExerciseMode.time;

  /// Prescribed work-interval length to count down from, if known:
  /// prefers an explicit slot duration, then a timed-interval block's
  /// per-round work length, then an AMRAP block's overall time cap.
  int? get _workTargetSeconds {
    final slot = widget.slot;
    if (slot.durationSeconds != null) {
      return slot.durationSeconds;
    }
    final block = widget.block;
    if (block is TimedIntervalBlock) {
      return block.workSeconds;
    }
    if (block is AmrapBlock) {
      return block.timeCapSeconds;
    }
    return null;
  }

  /// Prescribed rest length to count down from, if known: an explicit slot
  /// rest, a timed-interval block's rest, or a circuit's rest between
  /// rounds.
  int? get _restTargetSeconds {
    final slot = widget.slot;
    if (slot.restSeconds != null) {
      return slot.restSeconds;
    }
    final block = widget.block;
    if (block is TimedIntervalBlock) {
      return block.restSeconds;
    }
    if (block is CircuitBlock && block.restBetweenRoundsSeconds > 0) {
      return block.restBetweenRoundsSeconds;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    final slot = widget.slot;
    final actual = widget.initialActual;
    String text(String key, Object? fallback) =>
        widget.initialInput?.containsKey(key) == true
            ? widget.initialInput![key] as String
            : fallback?.toString() ?? '';
    if (recordsRepsAndWeight(widget.block, slot)) {
      final input = widget.initialInput ??
          initialActivityInput(widget.block, slot, actual);
      final rows = input['setInputs'] as List?;
      validateActivityInputSetCount(input);
      _legacyDraft = rows == null || input['legacyAggregate'] == true;
      for (final row in rows ??
          [
            {'reps': input['reps'] ?? '', 'weight': input['weight'] ?? ''}
          ]) {
        _setControllers.add((
          TextEditingController(text: row['reps'] as String),
          TextEditingController(text: row['weight'] as String),
        ));
      }
    }
    _durationController = TextEditingController(
      text: text('durationSeconds',
          actual == null ? slot.durationSeconds : actual.durationSeconds),
    );
    final targetAttempts = widget.block is ClimbingRouteBlock
        ? (widget.block as ClimbingRouteBlock).targetAttempts
        : null;
    _attemptsController = TextEditingController(
      text: text('attempts', actual == null ? targetAttempts : actual.attempts),
    );
    _roundsController = TextEditingController(
        text: text('roundsCompleted', actual?.roundsCompleted));
    _sent = widget.initialInput?['sent'] as bool? ?? actual?.sent ?? false;
    _restElapsedSeconds =
        widget.initialInput?['restSeconds'] as int? ?? actual?.restSeconds;
    if (widget.recordingEnabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _emitActual());
    }
  }

  @override
  void dispose() {
    for (final (reps, weight) in _setControllers) {
      reps.dispose();
      weight.dispose();
    }
    _durationController.dispose();
    _attemptsController.dispose();
    _roundsController.dispose();
    super.dispose();
  }

  void _emitActual() {
    final slot = widget.slot;
    widget.onInputChanged({
      if (recordsRepsAndWeight(widget.block, slot))
        'setInputs': [
          for (final (reps, weight) in _setControllers)
            {'reps': reps.text, 'weight': weight.text},
        ],
      if (_legacyDraft) 'legacyAggregate': true,
      'durationSeconds': _durationController.text,
      'attempts': _attemptsController.text,
      'roundsCompleted': _roundsController.text,
      'sent': _sent,
      'restSeconds': _restElapsedSeconds,
    });
    if (recordsRepsAndWeight(widget.block, slot)) {
      try {
        widget.onActualChanged(activityActualFromInput(widget.block, slot, {
          if (_legacyDraft) 'legacyAggregate': true,
          'setInputs': [
            for (final (reps, weight) in _setControllers)
              {'reps': reps.text, 'weight': weight.text},
          ],
          'restSeconds': _restElapsedSeconds,
        }));
      } on FormatException {
        // Incomplete entries are still saved in the raw draft.
      } on ArgumentError {
        // Completion validates all rows, including an empty set list.
      }
      return;
    }
    widget.onActualChanged(
      ExerciseActual(
        exerciseId: slot.exerciseId,
        mode: slot.mode,
        slotId: slot.slotId,
        durationSeconds:
            _isTimed ? int.tryParse(_durationController.text) : null,
        attempts: _isClimbing ? int.tryParse(_attemptsController.text) : null,
        sent: _isClimbing ? _sent : null,
        roundsCompleted: _isAmrap ? int.tryParse(_roundsController.text) : null,
        restSeconds: _restElapsedSeconds,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    _firstInvalidField = null;
    final theme = Theme.of(context);
    final slot = widget.slot;
    final block = widget.block;
    final hasInstructions =
        !(block is ClimbingRouteBlock && !block.hasExercise);
    final exerciseVersion = hasInstructions
        ? ref.watch(
            exerciseVersionByIdProvider(
              ExerciseVersionKey(slot.exerciseId, slot.exerciseVersion),
            ),
          )
        : null;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      slot.exerciseName ?? 'Exercise',
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  if (hasInstructions)
                    IconButton(
                      icon: const Icon(Icons.open_in_new, size: 18),
                      tooltip: 'View full exercise details',
                      onPressed: () => context.push(
                        '/exercises/${slot.exerciseId}'
                        '?version=${slot.exerciseVersion}',
                      ),
                    ),
                  Icon(
                    _expanded ? Icons.expand_less : Icons.expand_more,
                    color: theme.colorScheme.outline,
                  ),
                ],
              ),
            ),
            if (!_isClimbing) ...[
              const SizedBox(height: 2),
              Text(
                _prescriptionSummary(slot),
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (_expanded) ...[
              const SizedBox(height: 8),
              if (exerciseVersion != null)
                exerciseVersion.when(
                  data: (version) => _ExerciseContent(version: version),
                  loading: () => const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  ),
                  error: (error, stackTrace) => Text(userFacingError(error,
                      stackTrace: stackTrace,
                      fallback:
                          'Exercise details could not be loaded. Please try again.')),
                ),
              if (widget.recordingEnabled) ...[
                const SizedBox(height: 12),
                const Divider(),
                Text('Record actual', style: theme.textTheme.labelLarge),
                const SizedBox(height: 8),
                _buildActualInputs(),
                if (_restTargetSeconds != null) ...[
                  const SizedBox(height: 8),
                  WorkoutTimerWidget(
                    key: ValueKey('rest-timer-${slot.slotId}'),
                    label: 'Rest',
                    targetSeconds: _restTargetSeconds,
                    initialTargetSeconds: _restTimerTargetSeconds,
                    onTargetChanged: (seconds) =>
                        _restTimerTargetSeconds = seconds,
                    onElapsedChanged: (seconds) {
                      _restElapsedSeconds = seconds;
                      _emitActual();
                    },
                  ),
                ],
              ] else if (widget.initialActual != null &&
                  recordsRepsAndWeight(widget.block, slot)) ...[
                const SizedBox(height: 12),
                Text(widget.initialActual!.recordedSetSummary),
              ],
              if (widget.isAthlete && hasInstructions) ...[
                const SizedBox(height: 8),
                ExerciseNoteWidget(
                  exerciseTemplateId: slot.exerciseId,
                  exerciseName: slot.exerciseName ?? 'Exercise',
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildActualInputs() {
    if (_isClimbing) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _numberInput(_attemptsController, 'Attempts'),
          const SizedBox(height: 8),
          CheckboxListTile(
            value: _sent,
            onChanged: (value) {
              setState(() => _sent = value ?? false);
              _emitActual();
            },
            title: const Text('Sent the route'),
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: EdgeInsets.zero,
          ),
        ],
      );
    }
    if (_isAmrap) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          WorkoutTimerWidget(
            key: ValueKey('amrap-timer-${widget.slot.slotId}'),
            label: 'Time cap',
            targetSeconds: _workTargetSeconds,
            initialTargetSeconds: _workTimerTargetSeconds,
            onTargetChanged: (seconds) => _workTimerTargetSeconds = seconds,
          ),
          const SizedBox(height: 8),
          _numberInput(_roundsController, 'Rounds completed'),
        ],
      );
    }
    if (_isTimed) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          WorkoutTimerWidget(
            key: ValueKey('work-timer-${widget.slot.slotId}'),
            label: 'Work',
            targetSeconds: _workTargetSeconds,
            initialTargetSeconds: _workTimerTargetSeconds,
            onTargetChanged: (seconds) => _workTimerTargetSeconds = seconds,
            onElapsedChanged: (seconds) {
              _durationController.text = seconds.toString();
              _emitActual();
            },
          ),
          const SizedBox(height: 8),
          _numberInput(_durationController, 'Duration (seconds)'),
        ],
      );
    }
    final block = widget.block;
    final setsPerRound = widget.slot.sets ?? 1;
    // Saved or edited row counts need not match the prescribed round layout.
    final showRounds = block is CircuitBlock &&
        block.rounds > 1 &&
        !_legacyDraft &&
        _setControllers.length == setsPerRound * block.rounds;
    final setListError = _legacyDraft
        ? 'Confirm recorded sets.'
        : _setControllers.isEmpty
            ? 'Add at least one set.'
            : null;
    if (widget.showInputErrors && setListError != null) {
      _firstInvalidField = _setListErrorKey;
    }
    return Column(children: [
      if (widget.showInputErrors && setListError != null)
        Text(setListError,
            key: _setListErrorKey,
            style: TextStyle(color: Theme.of(context).colorScheme.error)),
      if (_legacyDraft)
        const Text('Individual sets were not recorded in this saved progress. '
            'Enter and confirm the sets you completed before finishing.'),
      if (_legacyDraft)
        TextButton(
          onPressed: () {
            setState(() => _legacyDraft = false);
            _emitActual();
          },
          child: const Text('Confirm these recorded sets'),
        ),
      for (var i = 0; i < _setControllers.length; i++) ...[
        if (showRounds && i % setsPerRound == 0)
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text('Round ${i ~/ setsPerRound + 1}',
                  style: Theme.of(context).textTheme.titleSmall),
            ),
          ),
        Padding(
          key: ObjectKey(_setControllers[i].$1),
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Set ${i + 1}'),
            const SizedBox(width: 8),
            Expanded(
                child: _numberInput(_setControllers[i].$1, 'Reps',
                    key: ValueKey('set-reps-${widget.slot.slotId}-$i'),
                    requiredValue: true,
                    maximum: 999999999999999)),
            const SizedBox(width: 8),
            Expanded(
                child: _numberInput(_setControllers[i].$2, 'Weight (lb)',
                    key: ValueKey('set-weight-${widget.slot.slotId}-$i'),
                    requiredValue: true,
                    maximum: 999999999999999)),
            IconButton(
              tooltip: 'Remove set ${i + 1}',
              onPressed: () {
                final removed = _setControllers[i];
                setState(() => _setControllers.removeAt(i));
                _fieldKeys.remove(removed.$1);
                _fieldKeys.remove(removed.$2);
                _emitActual();
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  removed.$1.dispose();
                  removed.$2.dispose();
                });
              },
              icon: const Icon(Icons.remove_circle_outline),
            ),
          ]),
        ),
      ],
      TextButton.icon(
        onPressed: _setControllers.length >= maxSetsPerExercise
            ? null
            : () {
                setState(() => _setControllers
                    .add((TextEditingController(), TextEditingController())));
                _emitActual();
              },
        icon: const Icon(Icons.add),
        label: const Text('Add set'),
      ),
      if (_setControllers.length >= maxSetsPerExercise)
        const Text(
            'Maximum 50 sets per exercise. Remove a set to add another.'),
    ]);
  }
}

class _ClimbingExerciseContent extends ConsumerWidget {
  const _ClimbingExerciseContent({required this.slot});

  final ExerciseSlot slot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final version = ref.watch(exerciseVersionByIdProvider(
      ExerciseVersionKey(slot.exerciseId, slot.exerciseVersion),
    ));
    return ExpansionTile(
      title: const Text('Exercise details'),
      initiallyExpanded: true,
      trailing: IconButton(
        tooltip: 'View full exercise details',
        icon: const Icon(Icons.open_in_new, size: 18),
        onPressed: () => context.push(
          '/exercises/${slot.exerciseId}?version=${slot.exerciseVersion}',
        ),
      ),
      children: [
        version.when(
          data: (value) => _ExerciseContent(version: value),
          loading: () => const Padding(
            padding: EdgeInsets.all(8),
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          error: (error, stackTrace) => Text(userFacingError(error,
              stackTrace: stackTrace,
              fallback:
                  'Exercise details could not be loaded. Please try again.')),
        ),
      ],
    );
  }
}

/// Renders an exercise version's video, description, and (length-limited,
/// scrollable) instructions.
class _ExerciseContent extends StatelessWidget {
  const _ExerciseContent({required this.version});

  final ExerciseVersion? version;

  @override
  Widget build(BuildContext context) {
    final version = this.version;
    if (version == null) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final videoUrl = version.videoUrl;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (videoUrl != null && videoUrl.trim().isNotEmpty) ...[
          ExerciseVideoPreview(url: videoUrl.trim()),
          const SizedBox(height: 8),
        ],
        if (version.description.trim().isNotEmpty) ...[
          Text(version.description, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 8),
        ],
        if (version.instructions.trim().isNotEmpty) ...[
          Text('Instructions', style: theme.textTheme.labelLarge),
          const SizedBox(height: 4),
          BoundedScrollableText(
            version.instructions,
            style: theme.textTheme.bodyMedium,
          ),
        ],
      ],
    );
  }
}
