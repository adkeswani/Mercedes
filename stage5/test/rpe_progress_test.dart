import 'package:flutter_test/flutter_test.dart';
import 'package:stage5/core/enums.dart';
import 'package:stage5/features/progress/domain/climbing_progress.dart';
import 'package:stage5/features/progress/domain/rpe_progress.dart';
import 'package:stage5/features/workouts/domain/climbing.dart';

import 'support/climbing_progress_fixtures.dart';

RpeObservation effort(
  String id,
  int? rpe,
  DateTime date, {
  String athlete = 'athlete',
}) =>
    RpeObservation(
      athleteId: athlete,
      instanceId: id,
      date: date,
      rpe: rpe,
      workoutName: 'Same title',
      workoutType: WorkoutType.fullBody,
      programLabel: 'Independent workout',
      templateId: 'template',
      version: 1,
    );

void main() {
  final range =
      ProgressRange(start: DateTime(2026, 11, 6), end: DateTime(2026, 11, 7));

  test(
      'RPE preserves same-time workouts and fractional means, not missing zeros',
      () {
    final date = DateTime(2026, 11, 6, 12);
    final report = RpeProgressReport(range, [
      effort('a', 6, date),
      effort('b', 7, date),
      effort('c', 7, date),
      effort('missing', null, date),
      effort('invalid', 11, date),
      effort('a', 6, date),
      effort('before', 10, DateTime(2026, 11, 5, 23, 59)),
      effort('after', 10, DateTime(2026, 11, 8)),
    ]);
    expect(report.observations, hasLength(5));
    final buckets = report.bucketsFor(ProgressInterval.day);
    expect(buckets.first.recorded, hasLength(3));
    expect(buckets.first.mean, closeTo(20 / 3, 1e-12));
    expect(buckets.last.mean, isNull);
    expect(
      report
          .excluding({('athlete', 'b')})
          .bucketsFor(ProgressInterval.day)
          .first
          .mean,
      6.5,
    );
    expect(report.excluding({('other', 'a')}).observations, hasLength(5));
    for (final interval in ProgressInterval.values) {
      expect(
        report.bucketsFor(interval).expand((bucket) => bucket.observations),
        hasLength(5),
      );
    }
  });

  test(
      'grade counts use recorded climb volume and isolate scales and selection',
      () {
    final report = ClimbingProgressReport(
      range: range,
      sessions: [
        progressSession(id: 'a', date: DateTime(2026, 11, 6)),
        progressSession(id: 'b', date: DateTime(2026, 11, 7)),
        progressSession(id: 'outside', date: DateTime(2026, 11, 5)),
      ],
    ).excluding({('athlete', 'b')});
    expect(
      report.current.gradeCounts(ClimbingGradingSystem.vScale),
      {'V2': 3, 'V4': 1, 'V8': 4},
    );
    expect(report.current.gradeCounts(ClimbingGradingSystem.yds), {'5.11a': 1});
    expect(
      report.sentOnly().current.gradeCounts(ClimbingGradingSystem.vScale),
      {'V2': 3, 'V4': 1},
    );
    expect(report.sentOnly().current.sessions.single.rpe, 7);
    expect(report.current.sessions.single.effort.recordedRpe, 7);
    final emptyClimbs = ClimbingSession.fromWorkout(
      progressInstance(actuals: []),
      progressVersion(),
    )!;
    expect(emptyClimbs.climbs, isEmpty);
    expect(emptyClimbs.effort.recordedRpe, 7);
  });
}
