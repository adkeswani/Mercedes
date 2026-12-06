import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:stage5/core/user_facing_error.dart';
import 'package:stage5/features/auth/presentation/auth_providers.dart';
import 'package:stage5/features/exercises/domain/exercise_template.dart';
import 'package:stage5/features/exercises/domain/youtube_channel.dart';
import 'package:stage5/features/exercises/presentation/exercise_providers.dart';
import 'package:stage5/features/exercises/presentation/youtube_library_panel.dart';
import 'package:stage5/features/library/domain/library_metadata.dart';
import 'package:stage5/features/library/presentation/library_providers.dart';

/// Sentinel value for the "create a new folder" option in the folder dropdown.
const _kNewFolderSentinel = '__new_folder__';

/// Create or edit an exercise template.
///
/// When [exerciseId] is null, creates a new template.
/// When [exerciseId] is provided, loads and edits an existing one.
class ExerciseFormScreen extends ConsumerStatefulWidget {
  const ExerciseFormScreen({super.key, this.exerciseId});

  final String? exerciseId;

  bool get isEditing => exerciseId != null;

  @override
  ConsumerState<ExerciseFormScreen> createState() => _ExerciseFormScreenState();
}

class _ExerciseFormScreenState extends ConsumerState<ExerciseFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _instructionsController = TextEditingController();
  final _videoUrlController = TextEditingController();

  bool _isLoading = false;
  bool _didLoadExisting = false;
  YoutubeVideoMetadata? _youtubeMetadata;
  String? _folderId;
  List<String> _existingTags = const [];

  @override
  void dispose() {
    _nameController.dispose();
    _descriptionController.dispose();
    _instructionsController.dispose();
    _videoUrlController.dispose();
    super.dispose();
  }

  void _populateFromTemplate(ExerciseTemplate template) {
    _nameController.text = template.name;
    _descriptionController.text = template.description;
    _instructionsController.text = template.instructions;
    _videoUrlController.text = template.videoUrl ?? '';
    _youtubeMetadata = template.youtubeMetadata;
    _folderId = template.folderId;
    _existingTags = template.tags;
  }

  void _attachYoutubeVideo(PublicYoutubeVideo video) {
    setState(() {
      _videoUrlController.text = video.canonicalUrl;
      _youtubeMetadata = video.metadata;
    });
  }

  void _removeYoutubeVideo() {
    setState(() {
      _videoUrlController.clear();
      _youtubeMetadata = null;
    });
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;

    final uid = ref.read(authStateProvider).value?.uid;
    if (uid == null) return;

    setState(() => _isLoading = true);

    try {
      final repo = ref.read(exerciseTemplateRepositoryProvider);
      final videoUrl = _videoUrlController.text.trim();

      if (widget.isEditing) {
        await repo.update(
          id: widget.exerciseId!,
          name: _nameController.text.trim(),
          description: _descriptionController.text.trim(),
          instructions: _instructionsController.text.trim(),
          userId: uid,
          videoUrl: videoUrl.isEmpty ? null : videoUrl,
          youtubeMetadata: _youtubeMetadata,
        );
        await repo.updateOrganization(
          id: widget.exerciseId!,
          tags: _existingTags,
          folderId: _folderId,
          userId: uid,
        );
      } else {
        await repo.create(
          name: _nameController.text.trim(),
          description: _descriptionController.text.trim(),
          instructions: _instructionsController.text.trim(),
          userId: uid,
          videoUrl: videoUrl.isEmpty ? null : videoUrl,
          youtubeMetadata: _youtubeMetadata,
          folderId: _folderId,
        );
      }

      if (mounted) context.pop();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(userFacingError(e,
                  fallback: 'Could not save instructions. Please try again.'))),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Load existing template for editing
    if (widget.isEditing && !_didLoadExisting) {
      final exercises = ref.watch(exerciseTemplatesProvider);
      exercises.whenData((list) {
        final match = list.where((e) => e.id == widget.exerciseId);
        if (match.isNotEmpty && !_didLoadExisting) {
          _didLoadExisting = true;
          _populateFromTemplate(match.first);
        }
      });
    }

    return Scaffold(
      appBar: AppBar(
        title:
            Text(widget.isEditing ? 'Edit instructions' : 'New instructions'),
        actions: [
          TextButton(
            onPressed: _isLoading ? null : _save,
            child: _isLoading
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Save'),
          ),
        ],
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: _nameController,
              decoration: const InputDecoration(
                labelText: 'Name',
                hintText: 'e.g. Barbell Back Squat',
              ),
              textCapitalization: TextCapitalization.words,
              validator: (v) =>
                  (v == null || v.trim().isEmpty) ? 'Name is required' : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _descriptionController,
              decoration: const InputDecoration(
                labelText: 'Description',
                hintText: 'Brief description of these instructions',
              ),
              textCapitalization: TextCapitalization.sentences,
              maxLines: 2,
              validator: (v) => (v == null || v.trim().isEmpty)
                  ? 'Description is required'
                  : null,
            ),
            const SizedBox(height: 16),
            _buildFolderField(),
            const SizedBox(height: 16),
            TextFormField(
              controller: _instructionsController,
              decoration: const InputDecoration(
                labelText: 'Instructions',
                hintText: 'Step-by-step instructions',
              ),
              textCapitalization: TextCapitalization.sentences,
              maxLines: 5,
              validator: (v) => (v == null || v.trim().isEmpty)
                  ? 'Instructions are required'
                  : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _videoUrlController,
              decoration: const InputDecoration(
                labelText: 'Video URL (optional)',
                hintText: 'https://...',
              ),
              keyboardType: TextInputType.url,
              onChanged: (value) {
                final metadata = _youtubeMetadata;
                if (metadata != null &&
                    value.trim() !=
                        'https://www.youtube.com/watch?v=${metadata.videoId}') {
                  setState(() => _youtubeMetadata = null);
                }
              },
            ),
            const SizedBox(height: 16),
            YoutubeLibraryPanel(
              attachedVideo: _youtubeMetadata,
              onAttach: _attachYoutubeVideo,
              onRemove: _removeYoutubeVideo,
              onReleaseCanarySave: _save,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFolderField() {
    final folders =
        ref.watch(libraryFoldersProvider(LibraryItemType.exercise)).valueOrNull ??
            const [];
    final value = folders.any((folder) => folder.id == _folderId)
        ? _folderId
        : null;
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
    if (value == _kNewFolderSentinel) {
      final uid = ref.read(authStateProvider).value?.uid;
      if (uid == null) return;
      final name = await _promptFolderName();
      if (name == null || name.trim().isEmpty) return;
      final newFolderId = await ref
          .read(libraryFolderRepositoryProvider(LibraryItemType.exercise))
          .create(name: name.trim(), userId: uid);
      if (mounted) setState(() => _folderId = newFolderId);
      return;
    }
    setState(() => _folderId = value);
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
