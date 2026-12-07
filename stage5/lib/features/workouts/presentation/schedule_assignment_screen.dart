import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:stage5/core/enums.dart';
import 'package:stage5/core/user_facing_error.dart';
import 'package:stage5/features/auth/presentation/app_entry_providers.dart';
import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/programs/domain/program.dart';

import 'package:stage5/features/programs/presentation/enrollment_providers.dart';
import 'package:stage5/features/programs/presentation/program_providers.dart';
import 'package:stage5/features/relationships/domain/trainer_client_relationship.dart';
import 'package:stage5/features/relationships/presentation/trainer_client_relationship_providers.dart';
import 'package:stage5/features/workouts/domain/workout_instance.dart';
import 'package:stage5/features/workouts/presentation/workout_instance_providers.dart';
import 'package:stage5/features/workouts/presentation/workout_providers.dart';

/// What is being assigned: a single (optionally recurring) workout, or an
/// entire program starting on a date.
enum _AssignmentType { workout, program }

/// Screen for assigning work to an athlete on a specific date.
///
/// Supports two modes via a toggle:
/// - Workout: a single workout with optional recurrence.
/// - Program: an entire published program starting on the chosen date.
///
/// The program the work attaches to can either be fixed by the caller
/// ([programId] non-null) or chosen on the screen ([programId] null) — used by
/// the trainer calendar and roster where the athlete is known but the program
/// is not yet picked. In Program mode the picker lists the coach's assignable
/// programs; in Workout mode it lists the programs the athlete is enrolled in.
class ScheduleAssignmentScreen extends ConsumerStatefulWidget {
  const ScheduleAssignmentScreen({
    super.key,
    this.programId,
    this.preselectedAthleteId,
    this.preselectedDate,
    this.startInProgramMode = false,
    this.selfService = false,
    this.preselectedWorkoutId,
  });

  final String? programId;
  final String? preselectedAthleteId;
  final DateTime? preselectedDate;
  final bool startInProgramMode;
  final bool selfService;
  final String? preselectedWorkoutId;

  @override
  ConsumerState<ScheduleAssignmentScreen> createState() =>
      _ScheduleAssignmentScreenState();
}

class _ScheduleAssignmentScreenState
    extends ConsumerState<ScheduleAssignmentScreen> {
  String? _selectedAthleteId;
  String? _selectedProgramId;
  String? _selectedWorkoutId;
  int? _selectedWorkoutVersion;
  WorkoutType? _selectedWorkoutType;
  late DateTime _selectedDate;
  late final String _programAssignmentRequestId;
  bool _isLoading = false;
  late _AssignmentType _type;
  ProgramRelationshipMode _relationshipMode =
      ProgramRelationshipMode.subscribed;
  final _athleteNames = <String, String>{};

  // Recurrence state
  bool _isRecurring = false;
  RecurrencePattern _recurrencePattern = RecurrencePattern.weekly;
  final Set<int> _selectedDays = {};
  int _intervalDays = 2;
  late DateTime _endDate;

  @override
  void initState() {
    super.initState();
    _selectedAthleteId = widget.preselectedAthleteId;
    _selectedProgramId = widget.programId;
    _type = widget.selfService
        ? _AssignmentType.workout
        : widget.startInProgramMode
            ? _AssignmentType.program
            : _AssignmentType.workout;
    _selectedDate =
        widget.preselectedDate ?? DateTime.now().add(const Duration(days: 1));
    _endDate = _selectedDate.add(const Duration(days: 28));
    _programAssignmentRequestId =
        '${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(this)}';
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked != null) {
      setState(() {
        _selectedDate = picked;
        // Keep end date at least on start date
        if (_endDate.isBefore(_selectedDate)) {
          _endDate = _selectedDate.add(const Duration(days: 28));
        }
      });
    }
  }

  Future<void> _pickEndDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _endDate,
      firstDate: _selectedDate,
      lastDate: _selectedDate.add(const Duration(days: 365)),
    );
    if (picked != null) {
      setState(() => _endDate = picked);
    }
  }

  String _formatDate(DateTime date) {
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }

  Widget _dateField({
    required String label,
    required DateTime date,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: InputDecorator(
          decoration: InputDecoration(
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
            ),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          ),
          child: Row(
            children: [
              Expanded(child: Text(_formatDate(date))),
              const Icon(Icons.calendar_today),
            ],
          ),
        ),
      ),
    );
  }

  int _previewCount() {
    if (!_isRecurring) return 1;
    final days = _recurrencePattern == RecurrencePattern.weekly ||
            _recurrencePattern == RecurrencePattern.biweekly
        ? (_selectedDays.isEmpty ? null : _selectedDays.toList())
        : null;
    return expandRecurrence(
      startDate: _formatDate(_selectedDate),
      pattern: _recurrencePattern,
      endDate: _formatDate(_endDate),
      daysOfWeek: days,
      intervalDays:
          _recurrencePattern == RecurrencePattern.custom ? _intervalDays : null,
    ).length;
  }

  Future<void> _assign() async {
    final uid = ref.read(authStateProvider).value?.uid;
    if (uid == null) return;

    if (_selectedAthleteId == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Select an athlete first')));
      return;
    }

    final programId = _selectedProgramId;
    if (programId == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Select a program first')));
      return;
    }

    if (_type == _AssignmentType.program) {
      setState(() => _isLoading = true);
      try {
        final result =
            await ref.read(workoutInstanceRepositoryProvider).assignProgram(
                  programId: programId,
                  athleteId: _selectedAthleteId!,
                  startDate: _formatDate(_selectedDate),
                  assignedBy: uid,
                  relationshipMode: _relationshipMode,
                  idempotencyKey: _programAssignmentRequestId,
                );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Assigned ${result.instanceCount} workouts'),
            ),
          );
          context.pop();
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(
              content: Text(userFacingError(e,
                  fallback:
                      'Could not assign the program. Please try again.'))));
        }
      } finally {
        if (mounted) setState(() => _isLoading = false);
      }
      return;
    }

    if (_selectedWorkoutId == null ||
        _selectedWorkoutVersion == null ||
        _selectedWorkoutType == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Select a workout first')));
      return;
    }

    setState(() => _isLoading = true);
    try {
      final repo = ref.read(workoutInstanceRepositoryProvider);

      if (_isRecurring) {
        final days = _recurrencePattern == RecurrencePattern.weekly ||
                _recurrencePattern == RecurrencePattern.biweekly
            ? (_selectedDays.isEmpty ? null : _selectedDays.toList())
            : null;
        final recurrence = Recurrence(
          pattern: _recurrencePattern,
          daysOfWeek: days,
          intervalDays: _recurrencePattern == RecurrencePattern.custom
              ? _intervalDays
              : null,
          endDate: _formatDate(_endDate),
        );

        final count = await repo.assignRecurringWorkouts(
          programId: programId,
          athleteId: _selectedAthleteId!,
          workoutTemplateId: _selectedWorkoutId!,
          workoutTemplateVersion: _selectedWorkoutVersion!,
          startDate: _formatDate(_selectedDate),
          workoutType: _selectedWorkoutType!,
          assignedBy: uid,
          recurrence: recurrence,
        );

        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('$count workouts scheduled')));
          context.pop();
        }
      } else {
        await repo.assignWorkout(
          programId: programId,
          athleteId: _selectedAthleteId!,
          workoutTemplateId: _selectedWorkoutId!,
          workoutTemplateVersion: _selectedWorkoutVersion!,
          scheduledDate: _formatDate(_selectedDate),
          workoutType: _selectedWorkoutType!,
          assignedBy: uid,
        );

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Workout scheduled for ${_formatDate(_selectedDate)}',
              ),
            ),
          );
          context.pop();
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(
            content: Text(userFacingError(e,
                fallback:
                    'Could not schedule the workout. Please try again.'))));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  static const _dayLabels = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  /// Builds dropdown items for the program picker, grouping programs under
  /// non-selectable folder headers (folders alphabetical, programs by name),
  /// with an "Ungrouped" section last when folders exist.
  List<DropdownMenuItem<String>> _groupedProgramItems(
    BuildContext context,
    List<Program> programs,
    List<ProgramFolder> folders,
  ) {
    final folderById = {for (final f in folders) f.id: f};
    final grouped = <String?, List<Program>>{};
    for (final p in programs) {
      final key = folderById.containsKey(p.folderId) ? p.folderId : null;
      grouped.putIfAbsent(key, () => []).add(p);
    }
    for (final list in grouped.values) {
      list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    }

    final headerStyle = Theme.of(context).textTheme.labelSmall?.copyWith(
          fontWeight: FontWeight.bold,
          color: Theme.of(context).colorScheme.primary,
        );

    final sortedFolders = [...folders]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

    final items = <DropdownMenuItem<String>>[];
    for (final folder in sortedFolders) {
      final progs = grouped[folder.id];
      if (progs == null || progs.isEmpty) continue;
      items.add(
        DropdownMenuItem<String>(
          value: '__hdr_${folder.id}',
          enabled: false,
          child: Text(folder.name, style: headerStyle),
        ),
      );
      for (final p in progs) {
        items.add(
          DropdownMenuItem<String>(
            value: p.id,
            child: Text(widget.selfService ? p.schedulingLabel : p.name),
          ),
        );
      }
    }

    final ungrouped = grouped[null] ?? const [];
    if (ungrouped.isNotEmpty) {
      if (items.isNotEmpty) {
        items.add(
          DropdownMenuItem<String>(
            value: '__hdr_ungrouped',
            enabled: false,
            child: Text('Ungrouped', style: headerStyle),
          ),
        );
      }
      for (final p in ungrouped) {
        items.add(
          DropdownMenuItem<String>(
            value: p.id,
            child: Text(widget.selfService ? p.schedulingLabel : p.name),
          ),
        );
      }
    }
    return items;
  }

  @override
  Widget build(BuildContext context) {
    final uid = ref.watch(authStateProvider).value?.uid;
    final individualId = uid == null ? null : Program.individualWorkoutsId(uid);
    if (widget.selfService && uid != null) {
      _selectedAthleteId ??= uid;
      _selectedProgramId ??= individualId;
    }
    final individualSelected =
        individualId != null && _selectedProgramId == individualId;
    final AsyncValue<List<ProgramWorkoutOption>> workoutOptionsAsync;
    if (widget.selfService &&
        _selectedProgramId != null &&
        !individualSelected) {
      workoutOptionsAsync = ref.watch(
        programWorkoutOptionsProvider(_selectedProgramId!),
      );
    } else if (widget.selfService && !individualSelected) {
      workoutOptionsAsync = const AsyncValue.data(<ProgramWorkoutOption>[]);
    } else {
      workoutOptionsAsync = ref.watch(workoutTemplatesProvider).whenData(
            (workouts) => workouts
                .map(
                  (workout) => ProgramWorkoutOption(
                    template: workout,
                    version: workout.currentVersion,
                  ),
                )
                .toList(),
          );
    }
    if (widget.preselectedWorkoutId != null && _selectedWorkoutId == null) {
      for (final option in workoutOptionsAsync.valueOrNull ?? const []) {
        if (option.template.id == widget.preselectedWorkoutId &&
            option.version > 0) {
          _selectedWorkoutId = option.template.id;
          _selectedWorkoutVersion = option.version;
          _selectedWorkoutType = option.template.workoutType;
          break;
        }
      }
    }
    final allPrograms = ref.watch(programsProvider).valueOrNull ?? const [];
    final folders = ref.watch(programFoldersProvider).valueOrNull ?? const [];
    final ownerEnrollments =
        ref.watch(ownerEnrollmentsProvider).valueOrNull ?? const [];
    final trainerClients =
        ref.watch(trainerClientsProvider).valueOrNull ?? const [];
    final enrolledPrograms = widget.selfService
        ? ref.watch(myEnrolledProgramsProvider).valueOrNull ?? const []
        : const <Program>[];

    final fixedProgram = widget.programId != null;
    final showProgramPicker = !fixedProgram;

    final enrolledProgramIds = {
      for (final e in ownerEnrollments)
        if (e.athleteId == _selectedAthleteId) e.programId,
    };

    final isSelf = _selectedAthleteId != null &&
        _selectedAthleteId == ref.watch(authStateProvider).value?.uid;

    // Programs offered by the in-screen picker, depending on mode.
    // Personal programs are only offered when assigning to yourself.
    final programModePrograms = allPrograms
        .where(
          (p) =>
              p.currentVersion > 0 &&
              (p.isAssignable || (isSelf && p.isPersonal)),
        )
        .toList();
    final workoutModePrograms = widget.selfService
        ? enrolledPrograms
        : allPrograms.where((p) => enrolledProgramIds.contains(p.id)).toList();
    final pickerPrograms = widget.selfService
        ? enrolledPrograms
        : _type == _AssignmentType.program
            ? programModePrograms
            : workoutModePrograms;

    Program? findProgram(String? id) {
      if (id == null) return null;
      for (final p in [...allPrograms, ...enrolledPrograms]) {
        if (p.id == id) return p;
      }
      return null;
    }

    final program = findProgram(_selectedProgramId);
    final programPublished = (program?.currentVersion ?? 0) > 0;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.selfService ? 'Schedule Workout' : 'Assign'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Assignment type toggle
          if (!widget.selfService) ...[
            Text(
              'What to assign',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            SegmentedButton<_AssignmentType>(
              segments: const [
                ButtonSegment(
                  value: _AssignmentType.workout,
                  label: Text('Workout'),
                  icon: Icon(Icons.fitness_center),
                ),
                ButtonSegment(
                  value: _AssignmentType.program,
                  label: Text('Program'),
                  icon: Icon(Icons.calendar_month),
                ),
              ],
              selected: {_type},
              onSelectionChanged: (selection) {
                setState(() {
                  _type = selection.first;
                  // The valid program set differs between modes; clear the
                  // in-screen selection so a stale program can't be assigned.
                  if (showProgramPicker) _selectedProgramId = null;
                });
              },
            ),
          ],
          if (_type == _AssignmentType.program &&
              _selectedProgramId != null &&
              !programPublished) ...[
            const SizedBox(height: 8),
            Text(
              'This program has no published version yet, so it cannot be '
              'assigned.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.error,
                  ),
            ),
          ],

          const SizedBox(height: 24),

          // Athlete picker
          Text('Athlete', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          if (widget.selfService)
            const ListTile(
              leading: Icon(Icons.person),
              title: Text('You'),
            )
          else if (widget.preselectedAthleteId != null)
            _buildFixedAthleteTile(widget.preselectedAthleteId!)
          else
            _buildAthleteDropdown(trainerClients),

          const SizedBox(height: 24),

          // Program picker (only when the caller didn't fix the program)
          if (showProgramPicker) ...[
            Text('Program', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            if (pickerPrograms.isEmpty &&
                !(widget.selfService && individualId != null))
              Text(
                widget.selfService
                    ? 'You are not actively enrolled in any programs'
                    : _type == _AssignmentType.program
                        ? 'No published programs available to assign'
                        : 'This athlete is not enrolled in any of your programs '
                            'yet. Assign a program first.',
              )
            else
              DropdownButtonFormField<String>(
                key: ValueKey(
                  'program-picker-${_type.name}-$_selectedAthleteId',
                ),
                initialValue: (individualSelected ||
                        pickerPrograms.any((p) => p.id == _selectedProgramId))
                    ? _selectedProgramId
                    : null,
                decoration: const InputDecoration(labelText: 'Select program'),
                items: [
                  if (widget.selfService && individualId != null)
                    DropdownMenuItem(
                      value: individualId,
                      child: const Text('Individual workouts'),
                    ),
                  ..._groupedProgramItems(
                    context,
                    pickerPrograms,
                    widget.selfService ? const [] : folders,
                  ),
                ],
                onChanged: (value) {
                  setState(() {
                    _selectedProgramId = value;
                    _selectedWorkoutId = null;
                    _selectedWorkoutVersion = null;
                    _selectedWorkoutType = null;
                  });
                },
              ),
            const SizedBox(height: 24),
          ],
          if (individualSelected)
            const Padding(
              padding: EdgeInsets.only(bottom: 16),
              child: Text(
                'Individual workouts — schedule from your published workout library, without a program.',
              ),
            ),

          // Program summary (program mode only)
          if (_type == _AssignmentType.program &&
              _selectedProgramId != null) ...[
            Card(
              child: ListTile(
                leading: const Icon(Icons.calendar_month),
                title: Text(program?.name ?? 'Program'),
                subtitle: Text(
                  programPublished
                      ? 'Workouts will be scheduled starting on the chosen '
                          'date'
                      : 'No published version',
                ),
              ),
            ),
            if (program?.isAssignable ?? false) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<ProgramRelationshipMode>(
                initialValue: _relationshipMode,
                decoration: const InputDecoration(
                  labelText: 'Program relationship',
                ),
                items: const [
                  DropdownMenuItem(
                    value: ProgramRelationshipMode.subscribed,
                    child: Text('Subscribed'),
                  ),
                  DropdownMenuItem(
                    value: ProgramRelationshipMode.copied,
                    child: Text('Independent copy'),
                  ),
                ],
                onChanged: (mode) {
                  if (mode != null) {
                    setState(() => _relationshipMode = mode);
                  }
                },
              ),
              const SizedBox(height: 8),
              Text(
                _relationshipMode == ProgramRelationshipMode.subscribed
                    ? 'Stays linked to the trainer program. Future program '
                        'updates are not applied automatically yet.'
                    : 'Creates an independent schedule that will not receive '
                        'future program updates.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 24),
          ],

          // Workout picker (workout mode only)
          if (_type == _AssignmentType.workout) ...[
            Text('Workout', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            if (widget.selfService && _selectedProgramId == null)
              const Text('Select a program first')
            else
              workoutOptionsAsync.when(
                data: (options) {
                  final published =
                      options.where((option) => option.version > 0).toList();
                  if (published.isEmpty) {
                    return Text(
                      widget.selfService
                          ? 'No workouts are available in this program'
                          : 'No published workouts available',
                    );
                  }
                  return DropdownButtonFormField<String>(
                    value: _selectedWorkoutId,
                    decoration: const InputDecoration(
                      labelText: 'Select workout',
                    ),
                    items: published.map((option) {
                      final workout = option.template;
                      return DropdownMenuItem(
                        value: workout.id,
                        child: Text('${workout.name} (v${option.version})'),
                      );
                    }).toList(),
                    onChanged: (value) {
                      final option = published.firstWhere(
                        (option) => option.template.id == value,
                      );
                      final workout = option.template;
                      setState(() {
                        _selectedWorkoutId = value;
                        _selectedWorkoutVersion = option.version;
                        _selectedWorkoutType = workout.workoutType;
                      });
                    },
                  );
                },
                loading: () => const CircularProgressIndicator(),
                error: (e, stackTrace) => Text(userFacingError(e,
                    stackTrace: stackTrace,
                    fallback: 'Could not load workouts. Please try again.')),
              ),
            const SizedBox(height: 24),
          ],

          // Start date picker
          Text(
            _type == _AssignmentType.program
                ? 'Start Date'
                : (_isRecurring ? 'Start Date' : 'Date'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          _dateField(
            label: _type == _AssignmentType.program || _isRecurring
                ? 'Start Date'
                : 'Date',
            date: _selectedDate,
            onTap: _pickDate,
          ),

          const SizedBox(height: 24),

          // Recurring toggle (workout mode only)
          if (_type == _AssignmentType.workout) ...[
            SwitchListTile(
              title: const Text('Recurring'),
              subtitle: const Text('Repeat on a schedule'),
              value: _isRecurring,
              onChanged: (value) => setState(() => _isRecurring = value),
            ),

            // Recurrence options (shown when recurring is on)
            if (_isRecurring) ...[
              const SizedBox(height: 16),

              // Pattern selector
              Text('Pattern', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              SegmentedButton<RecurrencePattern>(
                segments: const [
                  ButtonSegment(
                    value: RecurrencePattern.weekly,
                    label: Text('Weekly'),
                  ),
                  ButtonSegment(
                    value: RecurrencePattern.biweekly,
                    label: Text('Biweekly'),
                  ),
                  ButtonSegment(
                    value: RecurrencePattern.custom,
                    label: Text('Custom'),
                  ),
                ],
                selected: {_recurrencePattern},
                onSelectionChanged: (selection) {
                  setState(() => _recurrencePattern = selection.first);
                },
              ),

              const SizedBox(height: 16),

              // Days of week (for weekly/biweekly)
              if (_recurrencePattern == RecurrencePattern.weekly ||
                  _recurrencePattern == RecurrencePattern.biweekly) ...[
                Text(
                  'Days of Week',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  'If none selected, uses the start date\'s day',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: List.generate(7, (index) {
                    final day = index + 1; // 1=Mon..7=Sun
                    return FilterChip(
                      label: Text(_dayLabels[index]),
                      selected: _selectedDays.contains(day),
                      onSelected: (selected) {
                        setState(() {
                          if (selected) {
                            _selectedDays.add(day);
                          } else {
                            _selectedDays.remove(day);
                          }
                        });
                      },
                    );
                  }),
                ),
              ],

              // Interval days (for custom)
              if (_recurrencePattern == RecurrencePattern.custom) ...[
                Text(
                  'Repeat every N days',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.remove),
                      onPressed: _intervalDays > 1
                          ? () => setState(() => _intervalDays--)
                          : null,
                    ),
                    Text(
                      '$_intervalDays',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    IconButton(
                      icon: const Icon(Icons.add),
                      onPressed: _intervalDays < 30
                          ? () => setState(() => _intervalDays++)
                          : null,
                    ),
                    const Text(' days'),
                  ],
                ),
              ],

              const SizedBox(height: 16),

              // End date
              Text('End Date', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              _dateField(
                label: 'End Date',
                date: _endDate,
                onTap: _pickEndDate,
              ),

              const SizedBox(height: 12),

              // Preview count
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      const Icon(Icons.event_repeat),
                      const SizedBox(width: 12),
                      Text(
                        '${_previewCount()} workouts will be created',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],

          const SizedBox(height: 32),

          // Assign button
          FilledButton.icon(
            onPressed: _isLoading ? null : _assign,
            icon: _isLoading
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(_assignIcon()),
            label: Text(_assignLabel()),
          ),
        ],
      ),
    );
  }

  IconData _assignIcon() {
    if (_type == _AssignmentType.program) return Icons.calendar_month;
    return _isRecurring ? Icons.event_repeat : Icons.assignment_turned_in;
  }

  String _assignLabel() {
    if (_type == _AssignmentType.program) return 'Assign Program';
    return _isRecurring
        ? 'Schedule ${_previewCount()} Workouts'
        : 'Assign Workout';
  }

  Widget _buildFixedAthleteTile(String athleteId) {
    if (!_athleteNames.containsKey(athleteId)) {
      _athleteNames[athleteId] = 'Loading athlete…';
      ref.read(userProfileRepositoryProvider).getUserProfile(athleteId).then((
        profile,
      ) {
        if (mounted) {
          setState(() {
            _athleteNames[athleteId] =
                profile?.displayName ?? 'Athlete unavailable';
          });
        }
      });
    }
    return Card(
      child: ListTile(
        leading: const Icon(Icons.person),
        title: Text(_athleteNames[athleteId] ?? 'Athlete'),
      ),
    );
  }

  Widget _buildAthleteDropdown(List<TrainerClientRelationship> relationships) {
    final athleteIds = {
      for (final relationship in relationships) relationship.athleteId,
    }.toList();
    if (athleteIds.isEmpty) {
      return const Text('No athletes in your active roster yet');
    }
    final profileRepo = ref.read(userProfileRepositoryProvider);
    for (final id in athleteIds) {
      if (!_athleteNames.containsKey(id)) {
        _athleteNames[id] = 'Loading athlete…';
        profileRepo.getUserProfile(id).then((profile) {
          if (mounted) {
            setState(() {
              _athleteNames[id] = profile?.displayName ?? 'Athlete unavailable';
            });
          }
        });
      }
    }
    return DropdownButtonFormField<String>(
      initialValue:
          athleteIds.contains(_selectedAthleteId) ? _selectedAthleteId : null,
      decoration: const InputDecoration(labelText: 'Select athlete'),
      items: athleteIds.map((id) {
        return DropdownMenuItem(
          value: id,
          child: Text(_athleteNames[id] ?? 'Athlete'),
        );
      }).toList(),
      onChanged: (value) {
        setState(() {
          _selectedAthleteId = value;
          // Enrolled-program set changes with the athlete in workout mode.
          if (widget.programId == null) _selectedProgramId = null;
        });
      },
    );
  }
}
