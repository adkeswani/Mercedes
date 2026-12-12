import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:stage5/features/progress/domain/climbing_progress.dart';
import 'package:stage5/features/progress/domain/rpe_progress.dart';
import 'package:stage5/features/workouts/data/workout_local_day.dart';

/// Keeps fractional averages in the plot; individual values remain in details.
class RpeProgressChart extends StatelessWidget {
  const RpeProgressChart({
    required this.report,
    required this.interval,
    super.key,
  });

  final RpeProgressReport report;
  final ProgressInterval interval;

  @override
  Widget build(BuildContext context) {
    final buckets = report.bucketsFor(interval);
    final values = buckets.map((bucket) => bucket.mean).toList();
    final missing = report.observations
        .where((observation) => observation.recordedRpe == null)
        .length;
    return Card(
      key: const Key('progress-rpe-chart'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Workout RPE over time',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const Text('Overall workout effort · 1 (easiest) to 10 (hardest)'),
            Text(
              'Average RPE each ${interval.name.toLowerCase()} (2 decimals). '
              'Tap a point for workouts.',
            ),
            if (missing > 0)
              Text(
                '$missing ${missing == 1 ? 'workout has' : 'workouts have'} no recorded RPE.',
              ),
            if (values.every((value) => value == null))
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Text('No recorded workout RPE in this selection.'),
              )
            else
              LayoutBuilder(
                builder: (context, constraints) {
                  final width = math.max(
                    constraints.maxWidth - 28,
                    buckets.length * 76.0,
                  );
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(
                        width: 28,
                        height: 190,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text('10'),
                            Text('7'),
                            Text('4'),
                            Text('1'),
                          ],
                        ),
                      ),
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: SizedBox(
                            width: width,
                            child: Column(
                              children: [
                                SizedBox(
                                  height: 190,
                                  child: Stack(
                                    children: [
                                      Positioned.fill(
                                        child: CustomPaint(
                                          key: const Key('progress-rpe-lines'),
                                          painter: RpeChartPainter(
                                            values,
                                            Theme.of(context)
                                                .colorScheme
                                                .primary,
                                            Theme.of(context)
                                                .colorScheme
                                                .outlineVariant,
                                          ),
                                        ),
                                      ),
                                      Row(
                                        children: [
                                          for (var i = 0;
                                              i < buckets.length;
                                              i++)
                                            Expanded(
                                              child: SizedBox(
                                                height: 190,
                                                child: Tooltip(
                                                  message:
                                                      _description(buckets[i]),
                                                  child: Semantics(
                                                    button: true,
                                                    label:
                                                        '${_description(buckets[i])}. View workouts.',
                                                    child: InkWell(
                                                      key: Key(
                                                        'progress-rpe-$i',
                                                      ),
                                                      onTap: () =>
                                                          _showRpeSources(
                                                        context,
                                                        buckets[i],
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                Row(
                                  children: [
                                    for (final bucket in buckets)
                                      Expanded(
                                        child: Text(
                                          '${calendarDate(bucket.range.start)}\n'
                                          '${bucket.mean?.toStringAsFixed(2) ?? 'Not recorded'}',
                                          textAlign: TextAlign.center,
                                          style: Theme.of(context)
                                              .textTheme
                                              .labelSmall,
                                        ),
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
    );
  }
}

String _description(RpeBucket bucket) => '${bucket.range.label}. Average RPE: '
    '${bucket.mean?.toStringAsFixed(2) ?? 'Not recorded'}. '
    '${bucket.recorded.length} recorded workouts';

Future<void> _showRpeSources(BuildContext context, RpeBucket bucket) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => SizedBox(
        height: MediaQuery.sizeOf(context).height * .8,
        child: ListView(
          key: const Key('rpe-source-sheet'),
          padding: const EdgeInsets.all(20),
          children: [
            Row(
              children: [
                Expanded(child: Text(_description(bucket))),
                IconButton(
                  tooltip: 'Close workout details',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            if (bucket.observations.isEmpty)
              const Text('No completed workouts in this interval.'),
            for (final observation in bucket.observations)
              ListTile(
                title: Text('${observation.workoutName} · '
                    'RPE ${observation.recordedRpe ?? 'not recorded'}'),
                subtitle: Text('${observation.programLabel}\n'
                    '${observation.date.toString().substring(0, 16)}'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  Navigator.pop(context);
                  context.push('/athlete/workouts/${observation.instanceId}');
                },
              ),
          ],
        ),
      ),
    );

class RpeChartPainter extends CustomPainter {
  RpeChartPainter(List<double?> values, this.color, this.gridColor)
      : values = List.unmodifiable(values);
  final List<double?> values;
  final Color color;
  final Color gridColor;

  @override
  void paint(Canvas canvas, Size size) {
    const inset = 8.0;
    double y(double value) =>
        inset + (10 - value) / 9 * (size.height - inset * 2);
    final grid = Paint()..color = gridColor;
    for (final tick in [1.0, 4.0, 7.0, 10.0]) {
      canvas.drawLine(Offset(0, y(tick)), Offset(size.width, y(tick)), grid);
    }
    Offset? previous;
    for (var i = 0; i < values.length; i++) {
      final value = values[i];
      if (value == null) {
        previous = null;
        continue;
      }
      final point = Offset((i + .5) * size.width / values.length, y(value));
      if (previous != null) {
        canvas.drawLine(
          previous,
          point,
          Paint()
            ..color = color
            ..strokeWidth = 2,
        );
      }
      canvas.drawCircle(point, 4, Paint()..color = color);
      previous = point;
    }
  }

  @override
  bool shouldRepaint(RpeChartPainter oldDelegate) =>
      !listEquals(values, oldDelegate.values) ||
      color != oldDelegate.color ||
      gridColor != oldDelegate.gridColor;
}
