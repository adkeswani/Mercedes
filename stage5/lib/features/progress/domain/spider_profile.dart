import 'dart:math' as math;

class SpiderAxis {
  factory SpiderAxis.fromMap(Map<String, dynamic> data) => SpiderAxis(
        name: data['name'] as String,
        value: (data['value'] as num).toDouble(),
      );
  const SpiderAxis({required this.name, required this.value});

  final String name;
  final double value;

  void validate() {
    if (name.trim().isEmpty || name.length > 60) {
      throw ArgumentError('Axis names must contain 1 to 60 characters.');
    }
    if (!value.isFinite || value < 0 || value > 1e100) {
      throw ArgumentError('Enter a number from 0 to 1e100.');
    }
  }

  Map<String, dynamic> toMap() => {'name': name.trim(), 'value': value};
}

class SpiderProfile {
  factory SpiderProfile.fromMap(String id, Map<String, dynamic> data) {
    final profile = SpiderProfile(
      id: id,
      ownerId: data['ownerId'] as String,
      name: data['name'] as String,
      revision: data['revision'] as int,
      axes: (data['axes'] as List)
          .map(
            (axis) => SpiderAxis.fromMap(
              Map<String, dynamic>.from(axis as Map),
            ),
          )
          .toList(),
    );
    profile.validate();
    return profile;
  }
  SpiderProfile({
    required this.id,
    required this.ownerId,
    required this.name,
    required List<SpiderAxis> axes,
    this.revision = 0,
  }) : axes = List.unmodifiable(axes);

  final String id;
  final String ownerId;
  final String name;
  final List<SpiderAxis> axes;
  final int revision;

  void validate() {
    if (name.trim().isEmpty || name.length > 80) {
      throw ArgumentError('Profile names must contain 1 to 80 characters.');
    }
    if (axes.length < 3 || axes.length > 12) {
      throw ArgumentError('Use 3 to 12 axes.');
    }
    for (final axis in axes) {
      axis.validate();
    }
  }

  double get scaleMaximum => spiderScaleMaximum(
        axes.fold<double>(
          0,
          (maximum, axis) => axis.value > maximum ? axis.value : maximum,
        ),
      );
}

double spiderScaleMaximum(double maximum) {
  if (!maximum.isFinite || maximum < 0 || maximum > 1e100) {
    throw ArgumentError.value(maximum, 'maximum');
  }
  if (maximum <= 5) return 5;
  var exponent = 1;
  while (true) {
    final magnitude = math.pow(10.0, exponent).toDouble();
    for (final factor in [1, 2, 5]) {
      final ceiling = factor * magnitude;
      if (maximum <= ceiling) return ceiling;
    }
    exponent++;
  }
}
