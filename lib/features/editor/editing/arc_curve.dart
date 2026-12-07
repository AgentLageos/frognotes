import 'dart:math';
import 'dart:ui';

import '../models/page/point.dart';
import '../models/page/stroke.dart';
import '../models/tools/line_tool.dart';

/// The handles of an [ArcCurve].
enum ArcHandle {
  /// The points defining the circle: with [ArcMode.center] [p0] is the centre and [p1] a point on
  /// the circle; with [ArcMode.threePoints] all three lie on the circle.
  p0,
  p1,
  p2,

  /// The ends of the drawn arc: drag along the circle to extend or shorten it.
  start,
  end,
}

/// A ring segment drawn with the line tool (arc type). First the circle is defined (centre and a
/// point on it, or three points on it) and shown as a guide; then a stroke along the guide draws
/// the arc, which follows the pen around the circle (also past half a turn). Until a touch next to
/// it, the defining points and the arc's ends stay draggable; then [toStroke] is committed as a
/// plain shape stroke. Immutable; page coordinates in mm, angles in radians (y down).
class ArcCurve {
  final ArcMode mode;

  /// The defining points (see [ArcHandle.p0]); fewer than [anchorsNeeded] while placing them.
  final List<Offset> anchors;

  /// Where the arc starts on the circle, null until one is drawn.
  final double? startAngle;

  /// Signed angle of the arc from [startAngle] (at most a full turn either way).
  final double sweep;

  final LineStyle style;
  final double dashOn;
  final double dashOff;
  final double dotSpacing;
  final Color color;
  final double width;

  const ArcCurve({
    required this.mode,
    required this.anchors,
    this.startAngle,
    this.sweep = 0,
    required this.style,
    required this.dashOn,
    required this.dashOff,
    required this.dotSpacing,
    required this.color,
    required this.width,
  });

  /// A new arc whose first defining point is [at] (with [ArcMode.center] the point on the circle
  /// starts there too and follows the pen).
  factory ArcCurve.start(LineTool tool, Offset at, Color color, double width) => ArcCurve(
        mode: tool.arcMode,
        anchors: tool.arcMode == ArcMode.center ? [at, at] : [at],
        style: tool.style,
        dashOn: tool.dashOn,
        dashOff: tool.dashOff,
        dotSpacing: tool.dotSpacing,
        color: color,
        width: width,
      );

  /// Circles larger than this (mm) count as none (three points almost on a line).
  static const double maxRadius = 5000;

  /// Arc ends closer than this (mm, along the circle) to a defining point snap to it.
  static const double anchorSnap = 1.5;

  int get anchorsNeeded => mode == ArcMode.center ? 2 : 3;

  /// All defining points placed (the circle may still be degenerate, see [circle]).
  bool get complete => anchors.length >= anchorsNeeded;

  bool get hasArc => startAngle != null && circle != null;

  ArcCurve _copy({List<Offset>? anchors, double? startAngle, bool clearArc = false, double? sweep}) => ArcCurve(
        mode: mode,
        anchors: anchors ?? this.anchors,
        startAngle: clearArc ? null : (startAngle ?? this.startAngle),
        sweep: clearArc ? 0 : (sweep ?? this.sweep),
        style: style,
        dashOn: dashOn,
        dashOff: dashOff,
        dotSpacing: dotSpacing,
        color: color,
        width: width,
      );

  /// The circle of the arc, or null while it is not defined (points missing, zero radius, or three
  /// points on a line).
  ({Offset center, double radius})? get circle {
    if (!complete) return null;
    if (mode == ArcMode.center) {
      final r = (anchors[1] - anchors[0]).distance;
      return r < 1e-6 || r > maxRadius ? null : (center: anchors[0], radius: r);
    }
    final c = circumcenter(anchors[0], anchors[1], anchors[2]);
    if (c == null) return null;
    final r = (anchors[0] - c).distance;
    return r > maxRadius ? null : (center: c, radius: r);
  }

  /// Centre of the circle through [a], [b] and [c], null if they lie on a line.
  static Offset? circumcenter(Offset a, Offset b, Offset c) {
    final d = 2 * (a.dx * (b.dy - c.dy) + b.dx * (c.dy - a.dy) + c.dx * (a.dy - b.dy));
    if (d.abs() < 1e-9) return null;
    final a2 = a.dx * a.dx + a.dy * a.dy;
    final b2 = b.dx * b.dx + b.dy * b.dy;
    final c2 = c.dx * c.dx + c.dy * c.dy;
    return Offset(
      (a2 * (b.dy - c.dy) + b2 * (c.dy - a.dy) + c2 * (a.dy - b.dy)) / d,
      (a2 * (c.dx - b.dx) + b2 * (a.dx - c.dx) + c2 * (b.dx - a.dx)) / d,
    );
  }

  /// [a] wrapped into (-pi, pi].
  static double wrap(double a) {
    var r = (a + pi) % (2 * pi);
    if (r < 0) r += 2 * pi;
    return r == 0 ? pi : r - pi;
  }

  double? endAngle() => startAngle == null ? null : startAngle! + sweep;

  /// Length of the arc (mm).
  double get length => circle == null ? 0 : sweep.abs() * circle!.radius;

  Offset _onCircle(double angle) {
    final c = circle!;
    return c.center + Offset(cos(angle), sin(angle)) * c.radius;
  }

  /// Angle of [pos] seen from the centre, snapped to a defining point on the circle nearby.
  double _angleOf(Offset pos) {
    final c = circle!;
    final a = atan2(pos.dy - c.center.dy, pos.dx - c.center.dx);
    double? best;
    var bestDistance = anchorSnap;
    for (final p in _anchorsOnCircle) {
      final pa = atan2(p.dy - c.center.dy, p.dx - c.center.dx);
      final d = wrap(pa - a).abs() * c.radius;
      if (d <= bestDistance) {
        best = pa;
        bestDistance = d;
      }
    }
    return best ?? a;
  }

  Iterable<Offset> get _anchorsOnCircle => mode == ArcMode.center ? anchors.skip(1) : anchors;

  /// The points of the arc: segments of at most half a millimetre, so it stays round when zoomed in.
  List<Offset> points() {
    final c = circle;
    final s = startAngle;
    if (c == null || s == null) return const [];
    final steps = max(8, min(4000, (sweep.abs() * c.radius / 0.5).ceil()));
    return [for (var i = 0; i <= steps; i++) _onCircle(s + sweep * i / steps)];
  }

  StrokeDash? get dash => switch (style) {
        LineStyle.solid => null,
        LineStyle.dashed => StrokeDash(on: dashOn, off: dashOff, solidFrom: 1 << 30),
        LineStyle.dotted => StrokeDash(on: 0, off: dotSpacing, solidFrom: 1 << 30),
      };

  Stroke toStroke({int? strokeID}) => Stroke(
        color: color,
        width: -1,
        strokeID: strokeID,
        kind: StrokeKind.shape,
        dash: dash,
        points: [for (final p in points()) PointModel(pos: p, width: width)],
      );

  /// The handles and where they are (arc ends first: they win over a defining point under them).
  /// Once the circle is complete, the defining points on it are no handles: a stroke starting on
  /// one draws the arc from there. Only the centre (centre mode) can still be moved.
  Map<ArcHandle, Offset> handles() => {
        if (hasArc) ArcHandle.start: _onCircle(startAngle!),
        if (hasArc) ArcHandle.end: _onCircle(startAngle! + sweep),
        for (var i = 0; i < anchors.length; i++)
          if (!complete || (mode == ArcMode.center && i == 0)) ArcHandle.values[i]: anchors[i],
      };

  /// The handle at [pos] within [radius] (closest first), or null.
  ArcHandle? hit(Offset pos, double radius) {
    ArcHandle? best;
    var bestDistance = radius;
    handles().forEach((handle, at) {
      final d = (pos - at).distance;
      if (d < bestDistance) {
        best = handle;
        bestDistance = d;
      }
    });
    return best;
  }

  /// Whether [pos] is within [tolerance] (mm) of the circle.
  bool nearCircle(Offset pos, double tolerance) {
    final c = circle;
    return c != null && ((pos - c.center).distance - c.radius).abs() <= tolerance;
  }

  /// A further defining point (three point mode, while placing).
  ArcCurve addAnchor(Offset at) => _copy(anchors: [...anchors, at]);

  /// The last defining point moved to [at] (while it is being placed).
  ArcCurve moveLastAnchor(Offset at) => _copy(anchors: [...anchors.take(anchors.length - 1), at]);

  /// Starts drawing a new arc at the angle of [pos] (replacing the one drawn before).
  ArcCurve beginSweep(Offset pos) => circle == null ? this : _copy(startAngle: _angleOf(pos), sweep: 0);

  /// The arc drawn on to the angle of [pos]: it follows the pen continuously around the circle, so
  /// it can grow past half a turn, up to a full one.
  ArcCurve sweepTo(Offset pos) {
    final s = startAngle;
    if (s == null || circle == null) return this;
    final next = sweep + wrap(_angleOf(pos) - (s + sweep));
    return _copy(sweep: next.clamp(-2 * pi, 2 * pi));
  }

  /// This arc with [handle] dragged to [pos]. Arc ends follow the pen like [sweepTo]; a defining
  /// point moves from where it was in [before] (the arc at the start of the drag) by [pos] -
  /// [from], snapped to [grid] (mm) if set. The arc keeps its angles when the circle changes.
  ArcCurve drag(ArcHandle handle, {required ArcCurve before, required Offset from, required Offset pos, double? grid}) {
    switch (handle) {
      case ArcHandle.end:
        return sweepTo(pos);
      case ArcHandle.start:
        final s = startAngle;
        if (s == null || circle == null) return this;
        final d = wrap(_angleOf(pos) - s);
        final newSweep = (sweep - d).clamp(-2 * pi, 2 * pi);
        return _copy(startAngle: s + sweep - newSweep, sweep: newSweep);
      case ArcHandle.p0:
      case ArcHandle.p1:
      case ArcHandle.p2:
        final i = handle.index;
        if (i >= anchors.length) return this;
        final moved = snapToGrid(before.anchors[i] + (pos - from), grid);
        return _copy(anchors: [for (var k = 0; k < anchors.length; k++) k == i ? moved : anchors[k]]);
    }
  }

  static Offset snapToGrid(Offset p, double? grid) => grid == null || grid <= 0
      ? p
      : Offset((p.dx / grid).roundToDouble() * grid, (p.dy / grid).roundToDouble() * grid);

  /// Without the drawn arc (the circle stays).
  ArcCurve withoutArc() => _copy(clearArc: true);
}
