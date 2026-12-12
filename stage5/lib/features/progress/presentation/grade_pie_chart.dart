import 'package:flutter/material.dart';
import 'package:stage5/features/progress/domain/climbing_progress.dart';
import 'package:stage5/features/progress/presentation/workout_type_pie_chart.dart';
import 'package:stage5/features/workouts/domain/climbing.dart';

class GradePieChart extends StatelessWidget {
  const GradePieChart({
    required this.summary,
    required this.system,
    super.key,
  });
  final ClimbingSummary summary;
  final ClimbingGradingSystem system;

  @override
  Widget build(BuildContext context) {
    final counts = summary.gradeCounts(system);
    final total = counts.values.fold<int>(0, (a, b) => a + b);
    final colors = {
      for (final grade in counts.keys)
        grade: HSVColor.fromAHSV(
          1,
          (system.grades.indexOf(grade) * 137.5 + 210) % 360,
          .7,
          Theme.of(context).brightness == Brightness.dark ? .95 : .65,
        ).toColor(),
    };
    return Card(
      key: const Key('progress-grade-pie-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Recorded climbs by grade',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            Text('${system.label} · $total recorded climbs'),
            if (summary.incompleteSessions > 0)
              const Text('Unrecorded climb results are not included.'),
            if (total == 0)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Text('No recorded climbs for this grading system.'),
              )
            else ...[
              const SizedBox(height: 16),
              Center(
                child: Semantics(
                  image: true,
                  label:
                      'Grade distribution. ${counts.entries.map((entry) => '${entry.key}: ${entry.value} climbs').join(', ')}',
                  child: SizedBox.square(
                    dimension: 220,
                    child: CustomPaint(
                      key: const Key('progress-grade-pie'),
                      painter: ProgressPiePainter<String>(
                        counts: counts,
                        colors: colors,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 16,
                runSpacing: 12,
                children: [
                  for (final entry in counts.entries)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 12,
                          height: 12,
                          color: colors[entry.key],
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text('${entry.key}: ${entry.value} climbs '
                              '(${(100 * entry.value / total).toStringAsFixed(1)}%)'),
                        ),
                      ],
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
