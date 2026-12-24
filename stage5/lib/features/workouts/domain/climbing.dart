enum ClimbingGradingSystem { vScale, yds }

const maxClimbingRows = 9;
const maxClimbingCircuitRows = 30;
const freeClimbingExerciseId = 'builtin-free-climbing';
const climbingCircuitExerciseId = 'builtin-climbing-circuit';
const climbingRouteExerciseId = 'builtin-climbing-route';

void validateClimbingTimerSeconds(int? seconds) {
  if (seconds != null && seconds < 1) {
    throw ArgumentError('Climbing timer durations must be positive');
  }
}

const vScaleGrades = [
  'VB',
  'V0',
  'V1',
  'V2',
  'V3',
  'V4',
  'V5',
  'V6',
  'V7',
  'V8',
  'V9',
  'V10',
  'V11',
  'V12',
  'V13',
  'V14',
  'V15',
  'V16',
  'V17',
];
const ydsGrades = [
  '5.0',
  '5.1',
  '5.2',
  '5.3',
  '5.4',
  '5.5',
  '5.6',
  '5.7',
  '5.8',
  '5.9',
  '5.10a',
  '5.10b',
  '5.10c',
  '5.10d',
  '5.11a',
  '5.11b',
  '5.11c',
  '5.11d',
  '5.12a',
  '5.12b',
  '5.12c',
  '5.12d',
  '5.13a',
  '5.13b',
  '5.13c',
  '5.13d',
  '5.14a',
  '5.14b',
  '5.14c',
  '5.14d',
  '5.15a',
  '5.15b',
  '5.15c',
  '5.15d',
];

extension ClimbingGrades on ClimbingGradingSystem {
  List<String> get grades => switch (this) {
        ClimbingGradingSystem.vScale => vScaleGrades,
        ClimbingGradingSystem.yds => ydsGrades,
      };
  String get label => switch (this) {
        ClimbingGradingSystem.vScale => 'V-scale (bouldering)',
        ClimbingGradingSystem.yds => 'YDS (rope)',
      };
}

ClimbingGradingSystem parseGradingSystem(Object? value) {
  for (final system in ClimbingGradingSystem.values) {
    if (system.name == value) return system;
  }
  throw const FormatException('Unknown climbing grading system');
}

void validateClimbingGrade(ClimbingGradingSystem system, String grade) {
  if (!system.grades.contains(grade)) {
    throw ArgumentError('Select a canonical ${system.label} grade');
  }
}

void validateClimbingRowId(String rowId) {
  if (rowId.isEmpty || rowId.contains('/')) {
    throw ArgumentError('Climbing row ID must be nonempty and Firestore-safe');
  }
}

void validateClimbingRpe(int? rpe) {
  if (rpe != null && (rpe < 1 || rpe > 10)) {
    throw ArgumentError('RPE must be 1 through 10');
  }
}

void validateClimbingNote(String? note) {
  if (note != null && note.length > 4000) {
    throw ArgumentError('Climbing notes must be at most 4000 characters');
  }
}

void validateClimbingRowManifest(Object? value, List<String> rowIds) {
  if (value is! List || value.length != rowIds.length) {
    throw const FormatException('Climbing row ID manifest is invalid');
  }
  for (var i = 0; i < rowIds.length; i++) {
    if (value[i] != rowIds[i]) {
      throw const FormatException('Climbing row ID manifest is invalid');
    }
  }
}

class ClimbingCircuitRow {
  const ClimbingCircuitRow({
    required this.rowId,
    required this.gradingSystem,
    required this.grade,
    required this.climbs,
    this.maxAttemptsPerClimb,
    this.workSeconds,
    this.restSeconds,
    this.notes,
  }) : isRest = false;
  const ClimbingCircuitRow.rest({
    required this.rowId,
    required int durationSeconds,
    this.notes,
  })  : restSeconds = durationSeconds,
        isRest = true,
        gradingSystem = ClimbingGradingSystem.vScale,
        grade = '',
        climbs = 0,
        maxAttemptsPerClimb = null,
        workSeconds = null;
  final String rowId;
  final ClimbingGradingSystem gradingSystem;
  final String grade;
  final int climbs;
  final int? maxAttemptsPerClimb;
  final int? workSeconds;
  final int? restSeconds;
  final String? notes;
  final bool isRest;

  void validate() {
    validateClimbingRowId(rowId);
    if (isRest) {
      if (restSeconds == null ||
          restSeconds! < 1 ||
          workSeconds != null ||
          maxAttemptsPerClimb != null) {
        throw ArgumentError('Rest rows require only a positive duration');
      }
      validateClimbingNote(notes);
      return;
    }
    validateClimbingGrade(gradingSystem, grade);
    if (climbs < 1) throw ArgumentError('Number of climbs must be positive');
    if (maxAttemptsPerClimb != null && maxAttemptsPerClimb! < 1) {
      throw ArgumentError('Max attempts per climb must be positive');
    }
    validateClimbingNote(notes);
    validateClimbingTimerSeconds(workSeconds);
    validateClimbingTimerSeconds(restSeconds);
  }

  Map<String, dynamic> toMap() => {
        'rowId': rowId,
        if (isRest) ...{
          'type': 'rest',
          'durationSeconds': restSeconds,
          'notes': notes,
        } else ...{
          'gradingSystem': gradingSystem.name,
          'grade': grade,
          'climbs': climbs,
          'maxAttemptsPerClimb': maxAttemptsPerClimb,
          if (workSeconds != null) 'workSeconds': workSeconds,
          if (restSeconds != null) 'restSeconds': restSeconds,
          'notes': notes,
        },
      };

  factory ClimbingCircuitRow.fromMap(Map<String, dynamic> map) {
    if (map['type'] == 'rest') {
      if (!map.keys
          .toSet()
          .difference({'rowId', 'type', 'durationSeconds', 'notes'}).isEmpty) {
        throw const FormatException('Unexpected rest prescription fields');
      }
      final row = ClimbingCircuitRow.rest(
        rowId: map['rowId'] as String,
        durationSeconds: map['durationSeconds'] as int,
        notes: map['notes'] as String?,
      );
      row.validate();
      return row;
    }
    if (map.containsKey('type')) {
      throw const FormatException('Unknown circuit row type');
    }
    final row = ClimbingCircuitRow(
      rowId: map['rowId'] as String,
      gradingSystem: parseGradingSystem(map['gradingSystem']),
      grade: map['grade'] as String,
      climbs: map['climbs'] as int,
      maxAttemptsPerClimb: map['maxAttemptsPerClimb'] as int?,
      workSeconds: map['workSeconds'] as int?,
      restSeconds: map['restSeconds'] as int?,
      notes: map['notes'] as String?,
    );
    row.validate();
    return row;
  }
}

class ClimbingCircuitResultRow {
  const ClimbingCircuitResultRow({
    required this.rowId,
    required this.completed,
    this.notes,
    this.rpe,
  });
  final String rowId;
  final bool completed;
  final String? notes;
  final int? rpe;

  void validate() {
    validateClimbingRowId(rowId);
    validateClimbingRpe(rpe);
    validateClimbingNote(notes);
  }

  Map<String, dynamic> toMap() => {
        'rowId': rowId,
        'completed': completed,
        'notes': notes,
        'rpe': rpe,
      };

  factory ClimbingCircuitResultRow.fromMap(Map<String, dynamic> map) {
    if (!map.keys
        .toSet()
        .difference({'rowId', 'completed', 'notes', 'rpe'}).isEmpty) {
      throw const FormatException('Unexpected circuit result fields');
    }
    final row = ClimbingCircuitResultRow(
      rowId: map['rowId'] as String,
      completed: map['completed'] as bool,
      notes: map['notes'] as String?,
      rpe: map['rpe'] as int?,
    );
    row.validate();
    return row;
  }
}

// Large circuits use a fixed status alphabet and a note-presence bit followed
// by the note. One bounded regex validates each complete result in rules;
// row identity still comes from the ordered, pinned rowIds manifest.
const _circuitStatuses = '0123456789ABCDEFGHIJKL';
List<String> encodeCircuitResults(List<ClimbingCircuitResultRow> rows) => [
      for (final row in rows)
        '${_circuitStatuses[(row.completed ? 11 : 0) + (row.rpe ?? 0)]}'
            '${row.notes == null ? '0' : '1${row.notes}'}',
    ];

List<ClimbingCircuitResultRow> decodeCircuitResults(
    List<dynamic> rows, Object? rawIds) {
  if (rawIds is! List || rawIds.length != rows.length) {
    throw const FormatException('Invalid circuit result manifest');
  }
  return [
    for (var i = 0; i < rows.length; i++)
      _decodeCircuitResult(rows[i], rawIds[i]),
  ];
}

ClimbingCircuitResultRow _decodeCircuitResult(Object? raw, Object? id) {
  if (id is! String) {
    throw const FormatException('Invalid circuit result');
  }
  if (raw is Map)
    return ClimbingCircuitResultRow.fromMap(Map<String, dynamic>.from(raw));
  if (raw is! String ||
      !RegExp(r'^[0-9A-L](?:0|1.{0,4000})$', dotAll: true).hasMatch(raw)) {
    throw const FormatException('Invalid packed circuit result');
  }
  final status = _circuitStatuses.indexOf(raw[0]);
  final rpe = status % 11;
  return ClimbingCircuitResultRow(
    rowId: id,
    completed: status >= 11,
    rpe: rpe == 0 ? null : rpe,
    notes: raw[1] == '0' ? null : raw.substring(2),
  )..validate();
}

class FreeClimbingResultRow {
  const FreeClimbingResultRow({
    required this.rowId,
    required this.gradingSystem,
    required this.grade,
    this.attempts,
    this.sent,
    this.climbs,
    this.notes,
  });
  final String rowId;
  final ClimbingGradingSystem gradingSystem;
  final String grade;
  final int? attempts;
  final bool? sent;
  // Read-only compatibility for historical grade-count results.
  final int? climbs;
  bool get isLegacy => climbs != null;
  final String? notes;

  void validate() {
    validateClimbingRowId(rowId);
    validateClimbingGrade(gradingSystem, grade);
    if (isLegacy) {
      if (climbs! < 1 || attempts != null || sent != null) {
        throw ArgumentError('Invalid legacy free climbing result');
      }
    } else if (attempts == null || attempts! < 1 || sent == null) {
      throw ArgumentError(
        'Each climb requires positive attempts and sent status',
      );
    }
    validateClimbingNote(notes);
  }

  Map<String, dynamic> toMap() => {
        'rowId': rowId,
        'gradingSystem': gradingSystem.name,
        'grade': grade,
        if (isLegacy)
          'climbs': climbs
        else ...{
          'attempts': attempts,
          'sent': sent,
        },
        'notes': notes,
      };

  factory FreeClimbingResultRow.fromMap(Map<String, dynamic> map) {
    if (!map.keys.toSet().difference({
      'rowId',
      'gradingSystem',
      'grade',
      'climbs',
      'attempts',
      'sent',
      'notes',
    }).isEmpty) {
      throw const FormatException('Unexpected free climbing result fields');
    }
    final row = FreeClimbingResultRow(
      rowId: map['rowId'] as String,
      gradingSystem: parseGradingSystem(map['gradingSystem']),
      grade: map['grade'] as String,
      climbs: map['climbs'] as int?,
      attempts: map['attempts'] as int?,
      sent: map['sent'] as bool?,
      notes: map['notes'] as String?,
    );
    row.validate();
    return row;
  }
}
