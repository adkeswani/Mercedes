import 'package:stage5/core/enums.dart';
import 'package:stage5/features/workouts/domain/climbing.dart';
import 'package:stage5/features/workouts/domain/climbing_video.dart';

const maxWorkoutBlocksPerVersion = 50;
const maxExerciseSlotsPerWorkoutVersion = 50;
const maxSetsPerExercise = 50;

void validateSetRowCount(int count) {
  if (count > maxSetsPerExercise) {
    throw const FormatException(
        'An exercise supports at most 50 sets. Ask the trainer to reduce the '
        'prescription to 50 or fewer total sets (including circuit rounds), '
        'or correct the saved set rows.');
  }
}

enum WorkoutBlockType {
  standardExercise,
  timedInterval,
  circuit,
  climbingRoute,
  amrap,
  climbingCircuit,
  freeClimbing,
}

String legacyExerciseSlotId(int sortOrder) => 'legacy-slot-$sortOrder';

String legacyWorkoutBlockId(int sortOrder) => 'legacy-block-$sortOrder';

void _validateStableId(String value, String fieldName) {
  if (value.isEmpty) {
    throw ArgumentError('$fieldName cannot be empty');
  }
  if (value.contains('/')) {
    throw ArgumentError('$fieldName cannot contain "/"');
  }
}

class ExerciseSlot {
  ExerciseSlot({
    required this.exerciseId,
    required this.sortOrder,
    required this.mode,
    String? slotId,
    this.exerciseVersion = 1,
    this.legacyStorageOrder,
    this.exerciseName,
    this.sets,
    this.reps,
    this.durationSeconds,
    this.weight,
    this.restSeconds,
    this.notes,
  }) : slotId = slotId ?? legacyExerciseSlotId(sortOrder);

  final String slotId;
  final String exerciseId;
  final int exerciseVersion;
  final int? legacyStorageOrder;
  final int sortOrder;
  final ExerciseMode mode;
  final String? exerciseName;
  final int? sets;
  final int? reps;
  final int? durationSeconds;
  final int? weight;
  final int? restSeconds;
  final String? notes;

  ExerciseSlot copyWith({
    String? slotId,
    String? exerciseId,
    int? exerciseVersion,
    int? legacyStorageOrder,
    int? sortOrder,
    ExerciseMode? mode,
    String? exerciseName,
    int? sets,
    int? reps,
    int? durationSeconds,
    int? weight,
    bool clearSets = false,
    bool clearReps = false,
    bool clearWeight = false,
    int? restSeconds,
    String? notes,
  }) {
    return ExerciseSlot(
      slotId: slotId ?? this.slotId,
      exerciseId: exerciseId ?? this.exerciseId,
      exerciseVersion: exerciseVersion ?? this.exerciseVersion,
      legacyStorageOrder: legacyStorageOrder ?? this.legacyStorageOrder,
      sortOrder: sortOrder ?? this.sortOrder,
      mode: mode ?? this.mode,
      exerciseName: exerciseName ?? this.exerciseName,
      sets: clearSets ? null : sets ?? this.sets,
      reps: clearReps ? null : reps ?? this.reps,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      weight: clearWeight ? null : weight ?? this.weight,
      restSeconds: restSeconds ?? this.restSeconds,
      notes: notes ?? this.notes,
    );
  }

  void validate() {
    _validateStableId(slotId, 'slotId');
    if (exerciseId.isEmpty) {
      throw ArgumentError('exerciseId cannot be empty');
    }
    if (exerciseVersion < 1) {
      throw ArgumentError('exerciseVersion must be >= 1');
    }
    if (legacyStorageOrder != null && legacyStorageOrder! < 0) {
      throw ArgumentError('legacyStorageOrder must be >= 0 when provided');
    }
    if (sortOrder < 0) {
      throw ArgumentError('sortOrder must be >= 0');
    }
    if (sets != null && (sets! < 1 || sets! > maxSetsPerExercise)) {
      throw ArgumentError('sets must be between 1 and 50 when provided');
    }
    if (reps != null && reps! < 1) {
      throw ArgumentError('reps must be >= 1 when provided');
    }
    if (weight != null && weight! < 0) {
      throw ArgumentError('weight must be >= 0 lb when provided');
    }
    if (durationSeconds != null && durationSeconds! < 1) {
      throw ArgumentError('durationSeconds must be >= 1 when provided');
    }
    if (restSeconds != null && restSeconds! < 0) {
      throw ArgumentError('restSeconds must be >= 0 when provided');
    }
  }
}

@Deprecated('Use ExerciseSlot. Prescriptions are now stable workout slots.')
typedef ExercisePrescription = ExerciseSlot;

sealed class WorkoutBlock {
  const WorkoutBlock({
    required this.blockId,
    required this.sortOrder,
    required this.slots,
    this.title,
    this.notes,
  });

  final String blockId;
  final int sortOrder;
  final List<ExerciseSlot> slots;
  final String? title;
  final String? notes;

  WorkoutBlockType get type;
  String? get videoUrl => null;

  WorkoutBlock copyWithSortOrder(int sortOrder);

  void validate() {
    _validateStableId(blockId, 'blockId');
    if (sortOrder < 0) {
      throw ArgumentError('sortOrder must be >= 0');
    }

    if (slots.isEmpty) {
      throw ArgumentError('Workout blocks must contain at least one slot');
    }
    final slotIds = <String>{};
    final slotSortOrders = <int>{};
    for (final slot in slots) {
      slot.validate();
      if (!slotIds.add(slot.slotId)) {
        throw ArgumentError('Exercise slot IDs must be unique within a block');
      }
      if (!slotSortOrders.add(slot.sortOrder)) {
        throw ArgumentError(
          'Exercise slot sortOrder values must be unique within a block',
        );
      }
    }
    for (var index = 0; index < slots.length; index++) {
      if (!slotSortOrders.contains(index)) {
        throw ArgumentError(
          'Exercise slot sortOrder values must be contiguous from 0',
        );
      }
    }
  }
}

bool recordsRepsAndWeight(WorkoutBlock block, ExerciseSlot slot) =>
    slot.mode == ExerciseMode.reps &&
    block is! TimedIntervalBlock &&
    block is! AmrapBlock &&
    block is! ClimbingRouteBlock &&
    block is! ClimbingCircuitBlock &&
    block is! FreeClimbingBlock;

class StandardExerciseBlock extends WorkoutBlock {
  StandardExerciseBlock({
    required super.blockId,
    required super.sortOrder,
    required ExerciseSlot exercise,
    super.title,
    super.notes,
  }) : super(slots: [exercise]);

  @override
  WorkoutBlockType get type => WorkoutBlockType.standardExercise;

  ExerciseSlot get exercise => slots.single;

  @override
  StandardExerciseBlock copyWithSortOrder(int sortOrder) {
    return StandardExerciseBlock(
      blockId: blockId,
      sortOrder: sortOrder,
      exercise: exercise,
      title: title,
      notes: notes,
    );
  }

  @override
  void validate() {
    super.validate();
    if (slots.length != 1) {
      throw ArgumentError('Standard exercise blocks require exactly one slot');
    }
  }
}

class TimedIntervalBlock extends WorkoutBlock {
  const TimedIntervalBlock({
    required super.blockId,
    required super.sortOrder,
    required super.slots,
    required this.rounds,
    required this.workSeconds,
    required this.restSeconds,
    super.title,
    super.notes,
  });

  final int rounds;
  final int workSeconds;
  final int restSeconds;

  @override
  WorkoutBlockType get type => WorkoutBlockType.timedInterval;

  @override
  TimedIntervalBlock copyWithSortOrder(int sortOrder) {
    return TimedIntervalBlock(
      blockId: blockId,
      sortOrder: sortOrder,
      slots: slots,
      rounds: rounds,
      workSeconds: workSeconds,
      restSeconds: restSeconds,
      title: title,
      notes: notes,
    );
  }

  @override
  void validate() {
    super.validate();
    if (rounds < 1) throw ArgumentError('rounds must be >= 1');
    if (workSeconds < 1) {
      throw ArgumentError('workSeconds must be >= 1');
    }
    if (restSeconds < 0) {
      throw ArgumentError('restSeconds must be >= 0');
    }
  }
}

class CircuitBlock extends WorkoutBlock {
  const CircuitBlock({
    required super.blockId,
    required super.sortOrder,
    required super.slots,
    required this.rounds,
    this.restBetweenRoundsSeconds = 0,
    super.title,
    super.notes,
  });

  final int rounds;
  final int restBetweenRoundsSeconds;

  @override
  WorkoutBlockType get type => WorkoutBlockType.circuit;

  @override
  CircuitBlock copyWithSortOrder(int sortOrder) {
    return CircuitBlock(
      blockId: blockId,
      sortOrder: sortOrder,
      slots: slots,
      rounds: rounds,
      restBetweenRoundsSeconds: restBetweenRoundsSeconds,
      title: title,
      notes: notes,
    );
  }

  @override
  void validate() {
    super.validate();
    if (rounds < 1) throw ArgumentError('rounds must be >= 1');
    if (restBetweenRoundsSeconds < 0) {
      throw ArgumentError('restBetweenRoundsSeconds must be >= 0');
    }
  }
}

/// As Many Rounds/Reps As Possible within a fixed, open time cap.
///
/// Unlike [TimedIntervalBlock] (fixed rounds, fixed work/rest) or
/// [CircuitBlock] (fixed rounds), an AMRAP block has no prescribed round
/// count: the athlete cycles through [slots] repeatedly until
/// [timeCapSeconds] elapses, and the recorded output is rounds (and
/// optionally partial-round progress) completed, not a duration.
class AmrapBlock extends WorkoutBlock {
  const AmrapBlock({
    required super.blockId,
    required super.sortOrder,
    required super.slots,
    required this.timeCapSeconds,
    super.title,
    super.notes,
  });

  final int timeCapSeconds;

  @override
  WorkoutBlockType get type => WorkoutBlockType.amrap;

  @override
  AmrapBlock copyWithSortOrder(int sortOrder) {
    return AmrapBlock(
      blockId: blockId,
      sortOrder: sortOrder,
      slots: slots,
      timeCapSeconds: timeCapSeconds,
      title: title,
      notes: notes,
    );
  }

  @override
  void validate() {
    super.validate();
    if (timeCapSeconds < 1) {
      throw ArgumentError('timeCapSeconds must be >= 1');
    }
  }
}

class ClimbingRouteBlock extends WorkoutBlock {
  ClimbingRouteBlock({
    required super.blockId,
    required super.sortOrder,
    ExerciseSlot? route,
    String? slotId,
    required this.grade,
    this.color = '',
    this.gradingSystem,
    this.targetAttempts,
    super.title,
    super.notes,
  }) : super(slots: [
          route ??
              ExerciseSlot(
                slotId: slotId ??
                    (throw ArgumentError('A route result slotId is required')),
                exerciseId: climbingRouteExerciseId,
                exerciseName: 'Climbing Route',
                sortOrder: 0,
                mode: ExerciseMode.reps,
              ),
        ]) {
    if (route != null && slotId != null && route.slotId != slotId) {
      throw ArgumentError('Route exercise and result slot IDs must match');
    }
  }

  final String grade;
  final String color;
  // Null identifies an unchanged legacy grade/color prescription.
  final ClimbingGradingSystem? gradingSystem;
  final int? targetAttempts;

  @override
  WorkoutBlockType get type => WorkoutBlockType.climbingRoute;

  ExerciseSlot get route => slots.single;
  bool get hasExercise => route.exerciseId != climbingRouteExerciseId;

  @override
  ClimbingRouteBlock copyWithSortOrder(int sortOrder) {
    return ClimbingRouteBlock(
      blockId: blockId,
      sortOrder: sortOrder,
      route: route,
      grade: grade,
      color: color,
      gradingSystem: gradingSystem,
      targetAttempts: targetAttempts,
      title: title,
      notes: notes,
    );
  }

  @override
  void validate() {
    super.validate();
    if (slots.length != 1) {
      throw ArgumentError('Climbing route blocks require exactly one slot');
    }
    if (!hasExercise &&
        (route.exerciseVersion != 1 ||
            route.sortOrder != 0 ||
            route.exerciseName != 'Climbing Route' ||
            route.mode != ExerciseMode.reps ||
            route.sets != null ||
            route.reps != null ||
            route.durationSeconds != null ||
            route.weight != null ||
            route.restSeconds != null ||
            route.notes != null)) {
      throw ArgumentError(
          'An unlinked route requires its built-in result slot');
    }
    if (grade.trim().isEmpty) {
      throw ArgumentError('grade cannot be empty');
    }
    if (gradingSystem != null) {
      validateClimbingGrade(gradingSystem!, grade);
      if (color.isNotEmpty) {
        throw ArgumentError('New climbing authoring uses grades, not colors');
      }
    } else if (color.trim().isEmpty) {
      throw ArgumentError('color cannot be empty');
    }

    if (targetAttempts != null && targetAttempts! < 1) {
      throw ArgumentError('targetAttempts must be >= 1 when provided');
    }
  }
}

class ClimbingCircuitBlock extends WorkoutBlock {
  ClimbingCircuitBlock({
    required super.blockId,
    required super.sortOrder,
    ExerciseSlot? exercise,
    String? slotId,
    required List<ClimbingCircuitRow> rows,
    this.videoUrl,
    super.title,
    super.notes,
  })  : rows = List.unmodifiable(rows),
        super(slots: [
          exercise ??
              ExerciseSlot(
                slotId: slotId ??
                    (throw ArgumentError(
                        'A circuit result slotId is required')),
                exerciseId: climbingCircuitExerciseId,
                exerciseName: 'Climbing Circuit',
                sortOrder: 0,
                mode: ExerciseMode.reps,
              ),
        ]) {
    if (exercise != null && slotId != null && exercise.slotId != slotId) {
      throw ArgumentError('Circuit exercise and result slot IDs must match');
    }
  }

  final List<ClimbingCircuitRow> rows;
  @override
  final String? videoUrl;
  ExerciseSlot get exercise => slots.single;
  bool get hasExercise => exercise.exerciseId != climbingCircuitExerciseId;
  @override
  WorkoutBlockType get type => WorkoutBlockType.climbingCircuit;

  @override
  ClimbingCircuitBlock copyWithSortOrder(int sortOrder) => ClimbingCircuitBlock(
        blockId: blockId,
        sortOrder: sortOrder,
        exercise: exercise,
        rows: rows,
        title: title,
        notes: notes,
        videoUrl: videoUrl,
      );

  @override
  void validate() {
    super.validate();
    if (slots.length != 1 || exercise.mode != ExerciseMode.reps) {
      throw ArgumentError(
          'Climbing circuit requires one climbing exercise slot');
    }
    if (!hasExercise &&
        (exercise.exerciseVersion != 1 ||
            exercise.sortOrder != 0 ||
            exercise.exerciseName != 'Climbing Circuit' ||
            exercise.sets != null ||
            exercise.reps != null ||
            exercise.durationSeconds != null ||
            exercise.weight != null ||
            exercise.restSeconds != null ||
            exercise.notes != null)) {
      throw ArgumentError(
          'An unlinked circuit requires its built-in result slot');
    }
    if (rows.isEmpty || rows.length > maxClimbingCircuitRows) {
      throw ArgumentError(
          'Climbing circuit requires 1–$maxClimbingCircuitRows rows');
    }
    final ids = <String>{};
    for (final row in rows) {
      row.validate();
      if (!ids.add(row.rowId))
        throw ArgumentError('Climbing row IDs must be unique');
    }
    validateClimbingNote(notes);
    validateClimbingVideoUrl(videoUrl);
  }
}

class FreeClimbingBlock extends WorkoutBlock {
  FreeClimbingBlock({
    required super.blockId,
    required super.sortOrder,
    required String slotId,
    ExerciseSlot? exercise,
    this.videoUrl,
    this.workSeconds,
    this.restSeconds,
    super.title,
    super.notes,
  }) : super(slots: [
          exercise ??
              ExerciseSlot(
                slotId: slotId,
                exerciseId: freeClimbingExerciseId,
                exerciseName: 'Free Climbing',
                sortOrder: 0,
                mode: ExerciseMode.reps,
              ),
        ]) {
    if (exercise != null && exercise.slotId != slotId) {
      throw ArgumentError(
          'Free climbing exercise and result slot IDs must match');
    }
  }

  ExerciseSlot get exercise => slots.single;
  bool get hasExercise => exercise.exerciseId != freeClimbingExerciseId;

  @override
  WorkoutBlockType get type => WorkoutBlockType.freeClimbing;
  @override
  final String? videoUrl;
  final int? workSeconds;
  final int? restSeconds;

  @override
  FreeClimbingBlock copyWithSortOrder(int sortOrder) => FreeClimbingBlock(
        blockId: blockId,
        sortOrder: sortOrder,
        slotId: slots.single.slotId,
        exercise: hasExercise ? exercise : null,
        title: title,
        notes: notes,
        videoUrl: videoUrl,
        workSeconds: workSeconds,
        restSeconds: restSeconds,
      );

  @override
  void validate() {
    super.validate();
    if (slots.length != 1 || exercise.mode != ExerciseMode.reps) {
      throw ArgumentError('Free climbing requires one climbing exercise slot');
    }
    if (!hasExercise &&
        (exercise.exerciseVersion != 1 ||
            exercise.sortOrder != 0 ||
            exercise.exerciseName != 'Free Climbing' ||
            exercise.sets != null ||
            exercise.reps != null ||
            exercise.durationSeconds != null ||
            exercise.weight != null ||
            exercise.restSeconds != null ||
            exercise.notes != null)) {
      throw ArgumentError('Unlinked free climbing requires its built-in slot');
    }
    validateClimbingNote(notes);
    validateClimbingVideoUrl(videoUrl);
    validateClimbingTimerSeconds(workSeconds);
    validateClimbingTimerSeconds(restSeconds);
  }
}

List<WorkoutBlock> legacyStandardBlocksFromSlots(
  List<ExerciseSlot> slots,
) {
  return [
    for (var index = 0; index < slots.length; index++)
      StandardExerciseBlock(
        blockId: legacyWorkoutBlockId(index),
        sortOrder: index,
        exercise: slots[index].copyWith(
          slotId: slots[index].slotId.isEmpty
              ? legacyExerciseSlotId(index)
              : slots[index].slotId,
          sortOrder: 0,
        ),
      ),
  ];
}
