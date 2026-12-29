import 'dart:math';
import 'dart:ui';

import 'package:frognotes/features/editor/models/tools/shape_tool.dart';

/// Corners of the shape tool's pentagon, hexagon and octagon, closed (the first corner repeated
/// at the end). The polygon is regular on a circle, stretched to an ellipse with half axes [rx]
/// and [ry] around [center]; negative half axes mirror it.
///
/// With a [grid], [center] must already lie on the grid or halfway between grid lines (it does
/// when it is a snapped point, or the middle of two). Regular polygons can't have all their corners
/// on a grid, so the half axes are changed to put one key corner on it; by symmetry its mirror
/// images land on the grid too:
///  * pentagon: the two corners of the base,
///  * hexagon: the four corners of the top and bottom edges (with a center on the grid also the
///    two side corners),
///  * octagon: all eight, the four side corners snapped on their own (nearly regular).
List<Offset> polygonCorners(ShapeShape shape, Offset center, double rx, double ry, {double? grid}) {
  final (sides, phase, ySign, key) = switch (shape) {
    ShapeShape.pentagon => (5, 0.0, -1.0, 2),      // point up; corner 2 is the right end of the base
    ShapeShape.hexagon => (6, pi / 6, 1.0, 0),     // flat top and bottom; corner 0 at the bottom right
    ShapeShape.octagon => (8, pi / 8, 1.0, 0),     // flat sides; corner 0 at the bottom right
    _ => throw ArgumentError.value(shape, 'shape', 'not a polygon'),
  };
  double angle(int k) => 2 * pi * k / sides + phase;
  Offset unit(int k) => Offset(sin(angle(k)), ySign * cos(angle(k)));

  if (grid != null && grid > 0) {
    double snap(double v) => (v / grid).roundToDouble() * grid;
    final u = unit(key);
    rx = (snap(center.dx + u.dx * rx) - center.dx) / u.dx;
    ry = (snap(center.dy + u.dy * ry) - center.dy) / u.dy;
  }

  final corners = [
    for (var k = 0; k < sides; k++) center + Offset(unit(k).dx * rx, unit(k).dy * ry),
  ];
  if (grid != null && grid > 0 && shape == ShapeShape.octagon) {
    // The side corners: one snapped, the others its mirror images (no rounding ties between them).
    double snap(double v) => (v / grid).roundToDouble() * grid;
    final side = corners[1] - center;
    final snapped = Offset(snap(center.dx + side.dx), snap(center.dy + side.dy)) - center;
    for (final k in const [1, 2, 5, 6]) {
      final d = corners[k] - center;
      corners[k] = center + Offset(snapped.dx.abs() * d.dx.sign, snapped.dy.abs() * d.dy.sign);
    }
  }
  return [...corners, corners.first];
}
