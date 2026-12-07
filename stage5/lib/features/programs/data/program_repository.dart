import 'package:cloud_firestore/cloud_firestore.dart';

import 'package:stage5/core/enums.dart';
import 'package:stage5/features/library/data/library_serialization.dart';
import 'package:stage5/features/library/domain/library_metadata.dart';
import 'package:stage5/features/programs/domain/program.dart';

/// Firestore repository for program CRUD and version publishing.
///
/// Targets `programs/{programId}` with sub-collection
/// `programVersions/{versionNumber}`.
class ProgramRepository {
  ProgramRepository({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> get _collection =>
      _firestore.collection('programs');

  /// Verifies the caller is the program owner. Throws [StateError] if not.
  Future<void> verifyOwnership(String programId, String userId) async {
    final doc = await _collection.doc(programId).get();
    if (!doc.exists) {
      throw StateError('Program $programId not found');
    }
    final ownerId = doc.data()?['ownerId'] as String?;
    if (ownerId != userId) {
      throw StateError('User $userId is not the owner of program $programId');
    }
    if (doc.data()?['systemKind'] != null) {
      throw StateError('System scheduling containers cannot be edited');
    }
  }

  /// Created only on submission of standalone scheduling, never on a read.
  /// A transaction retries concurrent creation and never replaces a collision.
  Future<String> ensureIndividualWorkouts(String userId) async {
    final id = Program.individualWorkoutsId(userId);
    final reference = _collection.doc(id);
    return _firestore.runTransaction((transaction) async {
      final existing = await transaction.get(reference);
      if (existing.exists) {
        final data = existing.data()!;
        if (data['ownerId'] != userId ||
            data['systemKind'] != Program.individualWorkoutsKind ||
            data['type'] != ProgramType.personal.name ||
            data['name'] != 'Individual workouts' ||
            data['status'] != ProgramStatus.published.name ||
            data['createdBy'] != userId ||
            data['currentVersion'] != 0 ||
            data['deletedAt'] != null) {
          throw StateError(
            'Individual workouts container ownership or ID collision',
          );
        }
        return id;
      }
      transaction.set(reference, {
        'name': 'Individual workouts',
        'ownerId': userId,
        'systemKind': Program.individualWorkoutsKind,
        'type': ProgramType.personal.name,
        'status': ProgramStatus.published.name,
        'currentVersion': 0,
        'createdBy': userId,
        'updatedBy': userId,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
        'deletedAt': null,
        'deletedBy': null,
      });
      return id;
    });
  }

  /// Streams all non-deleted programs owned by [userId],
  /// ordered by most recently updated first.
  Stream<List<Program>> watchAll(String userId) {
    return _collection
        .where('ownerId', isEqualTo: userId)
        .where('deletedAt', isNull: true)
        .orderBy('updatedAt', descending: true)
        .limit(maxLibraryItemsPerView + 1)
        .snapshots()
        .map(
          (snapshot) => snapshot.docs
              .map((doc) => _headerFromMap(doc.data(), doc.id))
              .where((program) => !program.isSystem)
              .take(maxLibraryItemsPerView)
              .toList(),
        );
  }

  /// Returns the program with [id], or null if not found or soft-deleted.
  Future<Program?> getById(String id) async {
    final doc = await _collection.doc(id).get();
    if (!doc.exists || doc.data() == null) return null;
    final program = _headerFromMap(doc.data()!, doc.id);
    return program.isDeleted ? null : program;
  }

  Stream<Program?> watchIndividualWorkouts(String userId) {
    return _collection
        .doc(Program.individualWorkoutsId(userId))
        .snapshots()
        .map(
      (snapshot) {
        if (!snapshot.exists) {
          return null;
        }
        final program = _headerFromMap(snapshot.data()!, snapshot.id);
        return program.isIndividualWorkouts && !program.isDeleted
            ? program
            : null;
      },
    );
  }

  /// Creates a new program. Returns the generated document ID.
  Future<String> create({
    required String name,
    required ProgramType type,
    required String userId,
    String? description,
    List<String> tags = const [],
    String? folderId,
    String? clientAthleteId,
    TemplateProvenance? provenance,
  }) async {
    final normalizedTags = normalizeLibraryTags(tags);
    await _validateCreationMetadata(
      userId: userId,
      folderId: folderId,
      clientAthleteId: clientAthleteId,
      provenance: provenance,
    );
    final docRef = _collection.doc();
    await docRef.set({
      'name': name,
      'description': description,
      'ownerId': userId,
      'type': type.name,
      'status': ProgramStatus.draft.name,
      'currentVersion': 0,
      'tags': normalizedTags,
      'folderId': folderId,
      'clientAthleteId': clientAthleteId,
      'provenance': provenanceToMap(
        provenance,
        copiedAt: FieldValue.serverTimestamp(),
      ),
      'typeWeightOverrides': null,
      'loadStrategyId': null,
      'createdBy': userId,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
      'updatedBy': userId,
      'deletedAt': null,
      'deletedBy': null,
    });
    return docRef.id;
  }

  /// Updates an existing program's editable fields.
  ///
  /// Throws [StateError] if the caller is not the program owner.
  Future<void> update({
    required String id,
    required String name,
    required String userId,
    String? description,
  }) async {
    await verifyOwnership(id, userId);
    await _collection.doc(id).update({
      'name': name,
      'description': description,
      'updatedAt': FieldValue.serverTimestamp(),
      'updatedBy': userId,
    });
  }

  /// Updates the program type (assignable ↔ personal).
  ///
  /// Throws [StateError] if the caller is not the program owner.
  Future<void> updateType({
    required String id,
    required ProgramType type,
    required String userId,
  }) async {
    await verifyOwnership(id, userId);
    await _collection.doc(id).update({
      'type': type.name,
      'updatedAt': FieldValue.serverTimestamp(),
      'updatedBy': userId,
    });
  }

  /// Moves the program into [folderId], or to "Uncategorized" when null.
  ///
  /// Throws [StateError] if the caller is not the program owner.
  Future<void> setFolder({
    required String id,
    required String? folderId,
    required String userId,
  }) async {
    await verifyOwnership(id, userId);
    if (folderId != null) {
      await verifyLibraryFolderOwnership(
        firestore: _firestore,
        folderId: folderId,
        itemType: LibraryItemType.program,
        userId: userId,
      );
    }
    await _collection.doc(id).update({
      'folderId': folderId,
      'updatedAt': FieldValue.serverTimestamp(),
      'updatedBy': userId,
    });
  }

  /// Updates stable tags and folder organization without publishing a version.
  Future<void> updateOrganization({
    required String id,
    required List<String> tags,
    required String? folderId,
    required String userId,
    String? clientAthleteId,
    bool updateClientScope = false,
  }) async {
    await verifyOwnership(id, userId);
    final normalizedTags = normalizeLibraryTags(tags);
    if (folderId != null) {
      await verifyLibraryFolderOwnership(
        firestore: _firestore,
        folderId: folderId,
        itemType: LibraryItemType.program,
        userId: userId,
      );
    }
    if (updateClientScope && clientAthleteId != null) {
      await verifyActiveClientScope(
        firestore: _firestore,
        trainerId: userId,
        clientAthleteId: clientAthleteId,
      );
    }
    await _collection.doc(id).update({
      'tags': normalizedTags,
      'folderId': folderId,
      if (updateClientScope) 'clientAthleteId': clientAthleteId,
      'updatedAt': FieldValue.serverTimestamp(),
      'updatedBy': userId,
    });
  }

  /// Soft-deletes the program.
  ///
  /// Throws [StateError] if the caller is not the program owner,
  /// or if athletes are actively enrolled.
  Future<void> softDelete(String id, String userId) async {
    await verifyOwnership(id, userId);

    // Block deletion if athletes are enrolled
    final enrollments = await _firestore
        .collection('enrollments')
        .where('programId', isEqualTo: id)
        .where('status', isEqualTo: 'active')
        .limit(1)
        .get();
    if (enrollments.docs.isNotEmpty) {
      throw StateError('Cannot delete program $id while athletes are enrolled');
    }
    await _collection.doc(id).update({
      'deletedAt': FieldValue.serverTimestamp(),
      'deletedBy': userId,
      'updatedAt': FieldValue.serverTimestamp(),
      'updatedBy': userId,
    });
  }

  /// Publishes a new version of the program as a Firestore transaction.
  ///
  /// Atomically:
  /// 1. Reads the header to get the current version number
  /// 2. Creates the version sub-doc with nextVersion
  /// 3. Increments the header's currentVersion and sets status to published
  ///
  /// Returns the new version number.
  Future<int> publishVersion({
    required String programId,
    required List<ProgramScheduleEntry> entries,
    required String userId,
    String? changeNote,
  }) async {
    await verifyOwnership(programId, userId);
    final version = ProgramVersion(
      versionNumber: 1,
      publishedAt: DateTime.now(),
      entries: entries,
      changeNote: changeNote,
    );
    version.validate();
    await _verifyScheduleEntries(entries, userId);
    return _firestore.runTransaction<int>((txn) async {
      final headerRef = _collection.doc(programId);
      final headerSnap = await txn.get(headerRef);

      if (!headerSnap.exists) {
        throw StateError('Program $programId not found');
      }
      if (headerSnap.data()!['ownerId'] != userId) {
        throw StateError('User $userId is not the owner of program $programId');
      }

      final currentVersion =
          (headerSnap.data()!['currentVersion'] as int?) ?? 0;
      final nextVersion = currentVersion + 1;
      final now = DateTime.now();

      final versionRef =
          headerRef.collection('programVersions').doc(nextVersion.toString());

      txn.set(versionRef, {
        'versionNumber': nextVersion,
        'publishedAt': Timestamp.fromDate(now),
        'entries': entries.map(_entryToMap).toList(),
        'changeNote': changeNote,
        'propagationState': ProgramPropagationState.pending.name,
        'propagationRequestedAt': FieldValue.serverTimestamp(),
        'propagationAttempt': 0,
        'propagationStartedAt': null,
        'propagationCompletedAt': null,
        'propagationFailedAt': null,
        'propagationError': null,
      });

      txn.update(headerRef, {
        'currentVersion': nextVersion,
        'status': ProgramStatus.published.name,
        'updatedAt': Timestamp.fromDate(now),
        'updatedBy': userId,
      });

      return nextVersion;
    });
  }

  /// Returns a specific version of the program, or null.
  Future<ProgramVersion?> getVersion(
    String programId,
    int versionNumber,
  ) async {
    final doc = await _collection
        .doc(programId)
        .collection('programVersions')
        .doc(versionNumber.toString())
        .get();
    if (!doc.exists || doc.data() == null) return null;
    return _versionFromMap(doc.data()!);
  }

  /// Streams all versions of a program, ordered by version number.
  Stream<List<ProgramVersion>> watchVersions(String programId) {
    return _collection
        .doc(programId)
        .collection('programVersions')
        .orderBy('versionNumber', descending: true)
        .snapshots()
        .map(
          (snapshot) =>
              snapshot.docs.map((doc) => _versionFromMap(doc.data())).toList(),
        );
  }

  /// Creates a copy of an existing program as a new draft.
  ///
  /// The copy inherits the name (with " (Copy)" suffix), description, type,
  /// and workout references from the latest published version. The copy
  /// starts as a draft with currentVersion=0 — the user must publish to
  /// create the first version.
  ///
  /// Returns the new program's document ID.
  Future<String> copyProgram({
    required String sourceProgramId,
    required String userId,
  }) async {
    final source = await getById(sourceProgramId);
    if (source == null) {
      throw StateError('Source program $sourceProgramId not found');
    }
    if (source.isSystem) {
      throw StateError('System scheduling containers cannot be copied');
    }

    // Create the new program header as a draft
    final newId = await create(
      name: '${source.name} (Copy)',
      type: source.type,
      userId: userId,
      description: source.description,
      tags: source.tags,
      folderId: source.ownerId == userId ? source.folderId : null,
      clientAthleteId: source.ownerId == userId ? source.clientAthleteId : null,
      provenance: TemplateProvenance(
        sourceTemplateId: source.id,
        sourceOwnerId: source.ownerId,
        sourceVersion: source.currentVersion,
        copiedAt: DateTime.now(),
        copiedBy: userId,
      ),
    );

    // If the source has published versions, copy the latest version's
    // workout list into the draft's local state. The user will see these
    // when they open the builder and can edit before publishing.
    // We don't auto-publish — the copy starts as a draft.

    return newId;
  }

  /// Returns the schedule entries from the latest published version,
  /// or an empty list if no versions exist.
  ///
  /// Used by the UI to pre-populate the draft when copying a program.
  Future<List<ProgramScheduleEntry>> getLatestEntries(String programId) async {
    final program = await getById(programId);
    if (program == null || program.currentVersion == 0) return [];

    final version = await getVersion(programId, program.currentVersion);
    return version?.entries ?? [];
  }

  // -- Serialization helpers --

  Program _headerFromMap(Map<String, dynamic> data, String id) {
    return Program(
      id: id,
      systemKind: data['systemKind'] as String?,
      name: data['name'] as String? ?? '',
      description: data['description'] as String?,
      ownerId: data['ownerId'] as String? ?? '',
      type: _parseProgramType(data['type'] as String?),
      status: _parseProgramStatus(data['status'] as String?),
      currentVersion: (data['currentVersion'] as int?) ?? 0,
      tags: libraryTagsFromMap(data['tags']),
      folderId: data['folderId'] as String?,
      clientAthleteId: data['clientAthleteId'] as String?,
      provenance: provenanceFromMap(data['provenance']),
      typeWeightOverrides: _parseTypeWeightOverrides(
        data['typeWeightOverrides'] as Map<String, dynamic>?,
      ),
      loadStrategyId: data['loadStrategyId'] as String?,
      createdBy: data['createdBy'] as String? ?? '',
      createdAt: _toDateTime(data['createdAt']),
      updatedAt: _toDateTime(data['updatedAt']),
      updatedBy:
          data['updatedBy'] as String? ?? data['createdBy'] as String? ?? '',
      deletedAt:
          data['deletedAt'] != null ? _toDateTime(data['deletedAt']) : null,
      deletedBy: data['deletedBy'] as String?,
    );
  }

  ProgramVersion _versionFromMap(Map<String, dynamic> data) {
    final entryList = (data['entries'] as List<dynamic>?) ?? [];
    return ProgramVersion(
      versionNumber: (data['versionNumber'] as int?) ?? 1,
      publishedAt: _toDateTime(data['publishedAt']),
      entries: entryList
          .map((e) => _entryFromMap(e as Map<String, dynamic>))
          .toList(),
      changeNote: data['changeNote'] as String?,
      propagationState: _parsePropagationState(
        data['propagationState'] as String?,
      ),
      propagationAttempt: (data['propagationAttempt'] as int?) ?? 0,
      propagationStartedAt: data['propagationStartedAt'] == null
          ? null
          : _toDateTime(data['propagationStartedAt']),
      propagationCompletedAt: data['propagationCompletedAt'] == null
          ? null
          : _toDateTime(data['propagationCompletedAt']),
      propagationFailedAt: data['propagationFailedAt'] == null
          ? null
          : _toDateTime(data['propagationFailedAt']),
      propagationError: data['propagationError'] as String?,
    );
  }

  ProgramScheduleEntry _entryFromMap(Map<String, dynamic> data) {
    return ProgramScheduleEntry(
      entryId: data['entryId'] as String?,
      workoutTemplateId: data['workoutTemplateId'] as String? ?? '',
      workoutTemplateVersion: (data['workoutTemplateVersion'] as int?) ?? 1,
      dayOffset: (data['dayOffset'] as int?) ?? 0,
      sortOrder: (data['sortOrder'] as int?) ?? 0,
      workoutName: data['workoutName'] as String?,
    );
  }

  Map<String, dynamic> _entryToMap(ProgramScheduleEntry entry) {
    return {
      'entryId': entry.resolvedEntryId,
      'workoutTemplateId': entry.workoutTemplateId,
      'workoutTemplateVersion': entry.workoutTemplateVersion,
      'dayOffset': entry.dayOffset,
      'sortOrder': entry.sortOrder,
      'workoutName': entry.workoutName,
    };
  }

  Future<void> _verifyScheduleEntries(
    List<ProgramScheduleEntry> entries,
    String userId,
  ) async {
    final references = <({String templateId, int version})>{};
    for (final entry in entries) {
      entry.validate();
      references.add((
        templateId: entry.workoutTemplateId,
        version: entry.workoutTemplateVersion,
      ));
    }
    for (final reference in references) {
      final headerRef =
          _firestore.collection('workoutTemplates').doc(reference.templateId);
      final header = await headerRef.get();
      final ownerId = header.data()?['ownerId'] as String? ??
          header.data()?['createdBy'] as String?;
      if (!header.exists || ownerId != userId) {
        throw StateError(
          'User $userId is not the owner of workout '
          '${reference.templateId}',
        );
      }
      final version = await headerRef
          .collection('workoutTemplateVersions')
          .doc(reference.version.toString())
          .get();
      final publishState = version.data()?['publishState'] as String?;
      if (!version.exists ||
          publishState == 'draft' ||
          publishState == 'deleting') {
        throw StateError(
          'Workout ${reference.templateId} version ${reference.version} '
          'is not published',
        );
      }
    }
  }

  Future<void> _validateCreationMetadata({
    required String userId,
    required String? folderId,
    String? clientAthleteId,
    required TemplateProvenance? provenance,
  }) async {
    if (userId.isEmpty) throw ArgumentError('userId cannot be empty');
    provenance?.validate();
    if (provenance != null && provenance.copiedBy != userId) {
      throw StateError('Copy provenance must identify its owner as copiedBy');
    }
    if (folderId != null) {
      await verifyLibraryFolderOwnership(
        firestore: _firestore,
        folderId: folderId,
        itemType: LibraryItemType.program,
        userId: userId,
      );
    }
    if (clientAthleteId != null) {
      await verifyActiveClientScope(
        firestore: _firestore,
        trainerId: userId,
        clientAthleteId: clientAthleteId,
      );
    }
  }

  static ProgramType _parseProgramType(String? value) {
    if (value == null) return ProgramType.assignable;
    return ProgramType.values.firstWhere(
      (e) => e.name == value,
      orElse: () => ProgramType.assignable,
    );
  }

  static ProgramStatus _parseProgramStatus(String? value) {
    if (value == null) return ProgramStatus.draft;
    return ProgramStatus.values.firstWhere(
      (e) => e.name == value,
      orElse: () => ProgramStatus.draft,
    );
  }

  static ProgramPropagationState _parsePropagationState(String? value) {
    return ProgramPropagationState.values.firstWhere(
      (state) => state.name == value,
      orElse: () => ProgramPropagationState.complete,
    );
  }

  static Map<WorkoutType, int>? _parseTypeWeightOverrides(
    Map<String, dynamic>? data,
  ) {
    if (data == null) return null;
    final result = <WorkoutType, int>{};
    for (final entry in data.entries) {
      final type = WorkoutType.values.firstWhere(
        (e) => e.name == entry.key,
        orElse: () => WorkoutType.fullBody,
      );
      result[type] = (entry.value as num).toInt();
    }
    return result.isEmpty ? null : result;
  }

  static DateTime _toDateTime(dynamic value) {
    if (value is Timestamp) return value.toDate();
    return DateTime.fromMillisecondsSinceEpoch(0);
  }
}
