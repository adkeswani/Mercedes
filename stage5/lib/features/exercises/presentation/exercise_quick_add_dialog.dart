import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:stage5/core/user_facing_error.dart';
import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/exercises/presentation/exercise_providers.dart';

class ExerciseQuickAddDialog extends ConsumerStatefulWidget {
  const ExerciseQuickAddDialog({super.key, required this.userId});

  final String userId;

  @override
  ConsumerState<ExerciseQuickAddDialog> createState() =>
      _ExerciseQuickAddDialogState();
}

class _ExerciseQuickAddDialogState
    extends ConsumerState<ExerciseQuickAddDialog> {
  final _formKey = GlobalKey<FormState>();
  final _rows = [_InstructionRow(), _InstructionRow()];
  bool _saving = false;
  int _created = 0;
  String? _error;

  @override
  void dispose() {
    for (final row in _rows) {
      row.dispose();
    }
    super.dispose();
  }

  String? _required(String? value) =>
      value == null || value.trim().isEmpty ? 'Required' : null;

  Future<void> _save() async {
    if (_saving || !_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });

    final saved = <_InstructionRow>[];
    try {
      final repository = ref.read(exerciseTemplateRepositoryProvider);
      for (final row in _rows) {
        if (ref.read(authStateProvider).valueOrNull?.uid != widget.userId) {
          throw StateError(
              'Your account changed. Reopen Quick add to continue.');
        }
        final description = row.description.text.trim();
        await repository.create(
          name: row.name.text.trim(),
          description: description,
          instructions: description,
          userId: widget.userId,
        );
        saved.add(row);
      }
      if (mounted) Navigator.of(context).pop(_created + saved.length);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _created += saved.length;
        for (final row in saved) {
          _rows.remove(row);
          row.dispose();
        }
        final accountChanged =
            ref.read(authStateProvider).valueOrNull?.uid != widget.userId;
        _error =
            '$_created created. ${userFacingError(error, fallback: accountChanged ? 'Your account changed. Reopen Quick add to continue.' : 'Could not create the next instruction.')}'
            '\nOnly unsaved rows remain.${accountChanged ? '' : ' Retry to continue.'}';
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(authStateProvider);
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        scrollable: true,
        title: const Text('Quick add instructions'),
        content: SizedBox(
          width: 640,
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Add a name and description for each instruction. '
                  'The description is also the initial instruction text. '
                  'You can edit these entries and attach videos later.',
                ),
                const SizedBox(height: 16),
                for (final row in _rows)
                  Padding(
                    key: ObjectKey(row),
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: TextFormField(
                                controller: row.name,
                                enabled: !_saving,
                                decoration: const InputDecoration(
                                  labelText: 'Name',
                                ),
                                textInputAction: TextInputAction.next,
                                validator: _required,
                              ),
                            ),
                            IconButton(
                              tooltip: 'Remove instruction',
                              onPressed: _saving || _rows.length == 1
                                  ? null
                                  : () => setState(() {
                                        _rows.remove(row);
                                        row.dispose();
                                      }),
                              icon: const Icon(Icons.remove_circle_outline),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        TextFormField(
                          controller: row.description,
                          enabled: !_saving,
                          decoration: const InputDecoration(
                            labelText: 'Description',
                          ),
                          minLines: 2,
                          maxLines: 4,
                          validator: _required,
                        ),
                      ],
                    ),
                  ),
                OutlinedButton.icon(
                  onPressed: _saving
                      ? null
                      : () => setState(() => _rows.add(_InstructionRow())),
                  icon: const Icon(Icons.add),
                  label: const Text('Add another instruction'),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed:
                _saving ? null : () => Navigator.of(context).pop(_created),
            child: const Text('Close'),
          ),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(_saving ? 'Creating...' : 'Create instructions'),
          ),
        ],
      ),
    );
  }
}

class _InstructionRow {
  final name = TextEditingController();
  final description = TextEditingController();

  void dispose() {
    name.dispose();
    description.dispose();
  }
}
