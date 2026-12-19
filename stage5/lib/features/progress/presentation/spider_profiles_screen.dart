import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stage5/features/auth/presentation/workspace_page_scaffold.dart';
import 'package:stage5/features/progress/data/spider_profile_repository.dart';
import 'package:stage5/features/progress/domain/spider_profile.dart';
import 'package:stage5/features/progress/presentation/spider_profile_chart.dart';
import 'package:stage5/features/progress/presentation/spider_profile_providers.dart';

class SpiderProfilesScreen extends ConsumerWidget {
  const SpiderProfilesScreen({super.key});

  Future<void> _edit(
    BuildContext context,
    WidgetRef ref, [
    SpiderProfile? profile,
  ]) async {
    final repository = ref.read(spiderProfileRepositoryProvider);
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          SpiderProfileEditor(repository: repository, profile: profile),
    );
  }

  Future<void> _delete(
    BuildContext context,
    WidgetRef ref,
    SpiderProfile profile,
  ) async {
    final repository = ref.read(spiderProfileRepositoryProvider);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete ${profile.name}?'),
        content:
            const Text('This permanently removes the profile and its axes.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await repository.delete(profile);
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not delete profile: $error')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profiles = ref.watch(spiderProfilesProvider);
    return WorkspacePageScaffold(
      appBar: AppBar(title: const Text('Profiles')),
      body: profiles.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Could not load profiles: $error'),
              TextButton(
                onPressed: () => ref.invalidate(spiderProfilesProvider),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
        data: (items) => SingleChildScrollView(
          key: const Key('spider-profiles-scroll'),
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FilledButton.icon(
                key: const Key('spider-profile-add'),
                onPressed: () => _edit(context, ref),
                icon: const Icon(Icons.add),
                label: const Text('Add profile'),
              ),
              const SizedBox(height: 12),
              const Text(
                'Your custom spider charts. Choose Edit to change a profile, then Save to keep your changes.',
              ),
              if (items.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Text('No profiles yet. Add your first profile.'),
                ),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, constraints) {
                  final columns = constraints.maxWidth >= 1000
                      ? 3
                      : constraints.maxWidth >= 650
                          ? 2
                          : 1;
                  final width =
                      (constraints.maxWidth - 16 * (columns - 1)) / columns;
                  return Wrap(
                    spacing: 16,
                    runSpacing: 16,
                    children: [
                      for (final profile in items)
                        SizedBox(
                          width: width,
                          child: Card(
                            key: Key('spider-profile-${profile.id}'),
                            margin: EdgeInsets.zero,
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    profile.name,
                                    style:
                                        Theme.of(context).textTheme.titleLarge,
                                  ),
                                  Text(
                                    'Scale: 0 to ${spiderValueLabel(profile.scaleMaximum)}',
                                  ),
                                  SpiderProfileChart(profile: profile),
                                  for (final axis in profile.axes)
                                    Text(
                                      '${axis.name}: ${spiderValueLabel(axis.value)}',
                                    ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 8,
                                    children: [
                                      OutlinedButton.icon(
                                        key: Key('spider-edit-${profile.id}'),
                                        onPressed: () =>
                                            _edit(context, ref, profile),
                                        icon: const Icon(Icons.edit_outlined),
                                        label: const Text('Edit'),
                                      ),
                                      TextButton(
                                        key: Key('spider-delete-${profile.id}'),
                                        onPressed: () =>
                                            _delete(context, ref, profile),
                                        child: const Text('Delete'),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AxisInput {
  _AxisInput({String name = '', String value = ''})
      : name = TextEditingController(text: name),
        value = TextEditingController(text: value);
  final TextEditingController name;
  final TextEditingController value;
  void dispose() {
    name.dispose();
    value.dispose();
  }
}

class SpiderProfileEditor extends StatefulWidget {
  const SpiderProfileEditor({
    required this.repository,
    this.profile,
    super.key,
  });
  final SpiderProfileRepository repository;
  final SpiderProfile? profile;

  @override
  State<SpiderProfileEditor> createState() => _SpiderProfileEditorState();
}

class _SpiderProfileEditorState extends State<SpiderProfileEditor> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final List<_AxisInput> _axes;
  bool _saving = false;
  bool _submitted = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.profile?.name ?? '');
    _axes = widget.profile?.axes
            .map(
              (axis) => _AxisInput(
                name: axis.name,
                value: spiderValueLabel(axis.value),
              ),
            )
            .toList() ??
        List.generate(3, (_) => _AxisInput());
  }

  @override
  void dispose() {
    _name.dispose();
    for (final axis in _axes) {
      axis.dispose();
    }
    super.dispose();
  }

  String? _valueError(String? text) {
    final value = double.tryParse(text?.trim() ?? '');
    if (value == null || !value.isFinite) return 'Enter a number';
    if (value < 0) return 'Use 0 or more';
    if (value > 1e100) return 'Use 1e100 or less';
    return null;
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _submitted = true;
      _error = null;
    });
    if (!_form.currentState!.validate()) return;
    final profile = SpiderProfile(
      id: widget.profile?.id ?? '',
      ownerId: widget.repository.userId,
      name: _name.text.trim(),
      revision: widget.profile?.revision ?? 0,
      axes: _axes
          .map(
            (axis) => SpiderAxis(
              name: axis.name.text.trim(),
              value: double.parse(axis.value.text.trim()),
            ),
          )
          .toList(),
    );
    setState(() => _saving = true);
    try {
      await widget.repository.save(profile);
      if (mounted) {
        setState(() => _saving = false);
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Could not save profile: $error';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_saving,
        child: AlertDialog(
          title: Text(widget.profile == null ? 'Add profile' : 'Edit profile'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Form(
                key: _form,
                autovalidateMode: _submitted
                    ? AutovalidateMode.onUserInteraction
                    : AutovalidateMode.disabled,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextFormField(
                      key: const Key('spider-profile-name'),
                      controller: _name,
                      enabled: !_saving,
                      maxLength: 80,
                      decoration: const InputDecoration(
                        labelText: 'Profile name',
                        border: OutlineInputBorder(),
                      ),
                      validator: (text) => (text?.trim().isEmpty ?? true)
                          ? 'Enter a name'
                          : null,
                    ),
                    const Text(
                      'Use 3 to 12 axes. Values must be 0 or more. All axes share one automatic scale.',
                    ),
                    for (var i = 0; i < _axes.length; i++)
                      Padding(
                        key: ObjectKey(_axes[i]),
                        padding: const EdgeInsets.only(top: 16),
                        child: Column(
                          children: [
                            Row(
                              children: [
                                Text('Axis ${i + 1}'),
                                const Spacer(),
                                IconButton(
                                  key: Key('spider-remove-axis-$i'),
                                  tooltip: 'Remove axis ${i + 1}',
                                  onPressed: _saving || _axes.length <= 3
                                      ? null
                                      : () {
                                          final removed = _axes[i];
                                          setState(() => _axes.removeAt(i));
                                          WidgetsBinding.instance
                                              .addPostFrameCallback(
                                            (_) => removed.dispose(),
                                          );
                                        },
                                  icon: const Icon(Icons.remove_circle_outline),
                                ),
                              ],
                            ),
                            TextFormField(
                              key: Key('spider-axis-name-$i'),
                              controller: _axes[i].name,
                              enabled: !_saving,
                              maxLength: 60,
                              decoration: const InputDecoration(
                                labelText: 'Axis name',
                                border: OutlineInputBorder(),
                              ),
                              validator: (text) =>
                                  (text?.trim().isEmpty ?? true)
                                      ? 'Enter an axis name'
                                      : null,
                            ),
                            TextFormField(
                              key: Key('spider-axis-value-$i'),
                              controller: _axes[i].value,
                              enabled: !_saving,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                              decoration: const InputDecoration(
                                labelText: 'Value',
                                border: OutlineInputBorder(),
                              ),
                              validator: _valueError,
                            ),
                          ],
                        ),
                      ),
                    TextButton.icon(
                      key: const Key('spider-add-axis'),
                      onPressed: _saving || _axes.length >= 12
                          ? null
                          : () => setState(() => _axes.add(_AxisInput())),
                      icon: const Icon(Icons.add),
                      label: const Text('Add axis'),
                    ),
                    if (_error != null)
                      Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: _saving ? null : () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const Key('spider-profile-save'),
              onPressed: _saving ? null : _save,
              child: Text(_saving ? 'Saving...' : 'Save'),
            ),
          ],
        ),
      );
}
