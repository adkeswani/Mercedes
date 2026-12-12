import 'package:stage5/core/enums.dart';
import 'package:stage5/features/progress/domain/climbing_progress.dart';

/// One workout's overall effort, independent of its exercise results.
class RpeObservation {
  const RpeObservation({
    required this.athleteId,
    required this.instanceId,
    required this.date,
    required this.rpe,
    required this.workoutName,
    required this.workoutType,
    required this.programLabel,
    required this.templateId,
    required this.version,
  });

  final String athleteId;
  final String instanceId;
  final DateTime date;
  final int? rpe;
  final String workoutName;
  final WorkoutType workoutType;
  final String programLabel;
  final String templateId;
  final int version;
  (String, String) get selectionKey => (athleteId, instanceId);

  /// Older histories can lack effort; invalid values are not plotted as zero.
  int? get recordedRpe => rpe != null && rpe! >= 1 && rpe! <= 10 ? rpe : null;
}

class RpeBucket {
  RpeBucket(this.range, Iterable<RpeObservation> observations)
      : observations = List.unmodifiable(observations);

  final ProgressRange range;
  final List<RpeObservation> observations;
  List<RpeObservation> get recorded =>
      observations.where((item) => item.recordedRpe != null).toList();
  double? get mean => recorded.isEmpty
      ? null
      : recorded.fold<int>(0, (sum, item) => sum + item.recordedRpe!) /
          recorded.length;
}

extension ClimbingSessionEffort on ClimbingSession {
  /// Overall effort is retained independently of climb-result filters.
  RpeObservation get effort => RpeObservation(
        athleteId: athleteId,
        instanceId: instanceId,
        date: date,
        rpe: rpe,
        workoutName: workoutName,
        workoutType: workoutType,
        programLabel: programLabel,
        templateId: templateId,
        version: version,
      );
}

/// Deduplicates by historical workout identity, never by title or template.
class RpeProgressReport {
  RpeProgressReport(this.range, Iterable<RpeObservation> source)
      : observations = List.unmodifiable(
          {
            for (final item in source)
              if (range.contains(item.date)) item.selectionKey: item,
          }.values.toList()
            ..sort((a, b) {
              final date = a.date.compareTo(b.date);
              return date != 0 ? date : a.instanceId.compareTo(b.instanceId);
            }),
        );

  final ProgressRange range;
  final List<RpeObservation> observations;

  RpeProgressReport excluding(Set<(String, String)> excluded) =>
      RpeProgressReport(
        range,
        observations.where((item) => !excluded.contains(item.selectionKey)),
      );

  List<RpeBucket> bucketsFor(ProgressInterval interval) {
    final buckets = <RpeBucket>[];
    var start = range.start;
    while (!start.isAfter(range.end)) {
      final next = interval.nextBoundary(start);
      final last = DateTime(next.year, next.month, next.day - 1);
      final bucketRange = ProgressRange(
        start: start,
        end: last.isAfter(range.end) ? range.end : last,
      );
      buckets.add(
        RpeBucket(
          bucketRange,
          observations.where((item) => bucketRange.contains(item.date)),
        ),
      );
      start = next;
    }
    return buckets;
  }
}
