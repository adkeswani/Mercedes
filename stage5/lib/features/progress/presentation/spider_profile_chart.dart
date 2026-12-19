import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:stage5/features/progress/domain/spider_profile.dart';

Color spiderProfileColor(String id, Brightness brightness) {
  final hash =
      id.codeUnits.fold<int>(0, (hash, unit) => (hash * 31 + unit) % 360);
  return HSVColor.fromAHSV(
    1,
    (hash + 210) % 360.0,
    .7,
    brightness == Brightness.dark ? .95 : .65,
  ).toColor();
}

String spiderValueLabel(double value) =>
    value == value.truncateToDouble() && value < 1e15
        ? value.toStringAsFixed(0)
        : value.toString();

class SpiderProfileChart extends StatelessWidget {
  const SpiderProfileChart({required this.profile, super.key});
  final SpiderProfile profile;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      image: true,
      label:
          '${profile.name}. Scale 0 to ${spiderValueLabel(profile.scaleMaximum)}. '
          '${profile.axes.map((axis) => '${axis.name}: ${spiderValueLabel(axis.value)}').join(', ')}',
      child: AspectRatio(
        aspectRatio: 1,
        child: CustomPaint(
          painter: SpiderProfilePainter(
            profile: profile,
            color: spiderProfileColor(profile.id, theme.brightness),
            textColor: theme.colorScheme.onSurface,
            gridColor: theme.colorScheme.outlineVariant,
            textDirection: Directionality.of(context),
          ),
        ),
      ),
    );
  }
}

class SpiderProfilePainter extends CustomPainter {
  SpiderProfilePainter({
    required this.profile,
    required this.color,
    required this.textColor,
    required this.gridColor,
    required this.textDirection,
  });
  final SpiderProfile profile;
  final Color color;
  final Color textColor;
  final Color gridColor;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = math.min(size.width, size.height) * .29;
    Offset point(int index, double fraction) {
      final angle = -math.pi / 2 + 2 * math.pi * index / profile.axes.length;
      return center +
          Offset(math.cos(angle), math.sin(angle)) * radius * fraction;
    }

    Path polygon(double Function(int) fraction) {
      final path = Path();
      for (var i = 0; i < profile.axes.length; i++) {
        final position = point(i, fraction(i));
        if (i == 0) {
          path.moveTo(position.dx, position.dy);
        } else {
          path.lineTo(position.dx, position.dy);
        }
      }
      return path..close();
    }

    final grid = Paint()
      ..color = gridColor
      ..style = PaintingStyle.stroke;
    for (var ring = 1; ring <= 5; ring++) {
      canvas.drawPath(polygon((_) => ring / 5), grid);
    }
    for (var i = 0; i < profile.axes.length; i++) {
      canvas.drawLine(center, point(i, 1), grid);
      final axis = profile.axes[i];
      final label = TextPainter(
        text: TextSpan(
          text: '${axis.name}\n${spiderValueLabel(axis.value)}',
          style: TextStyle(color: textColor, fontSize: 12),
        ),
        textAlign: TextAlign.center,
        textDirection: textDirection,
        maxLines: 3,
        ellipsis: '...',
      )..layout(maxWidth: size.width * .24);
      final anchor = point(i, 1.38);
      final x =
          (anchor.dx - label.width / 2).clamp(0.0, size.width - label.width);
      final y =
          (anchor.dy - label.height / 2).clamp(0.0, size.height - label.height);
      label.paint(canvas, Offset(x, y));
    }
    final shape = polygon((i) => profile.axes[i].value / profile.scaleMaximum);
    canvas.drawPath(shape, Paint()..color = color.withValues(alpha: .22));
    canvas.drawPath(
      shape,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    for (var i = 0; i < profile.axes.length; i++) {
      canvas.drawCircle(
        point(i, profile.axes[i].value / profile.scaleMaximum),
        3,
        Paint()..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(SpiderProfilePainter oldDelegate) =>
      profile != oldDelegate.profile ||
      color != oldDelegate.color ||
      textColor != oldDelegate.textColor ||
      gridColor != oldDelegate.gridColor ||
      textDirection != oldDelegate.textDirection;
}
