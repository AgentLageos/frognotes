import 'dart:math';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:frognotes/features/editor/editing/arc_curve.dart';
import 'package:frognotes/features/editor/models/tools/line_tool.dart';

/// Arcs of the line tool (ring segments on a circle from its centre or three points).

const black = Color(0xFF000000);

ArcCurve arc(ArcMode mode, Offset at) => ArcCurve.start(LineTool(line: LineType.arc, arcMode: mode), at, black, 0.4);

/// Circle of radius 10 around (50, 50), by its centre.
ArcCurve centred() => arc(ArcMode.center, const Offset(50, 50)).moveLastAnchor(const Offset(60, 50));

void main() {
  test('centre mode: centre and a point on the circle give the circle', () {
    final c = centred().circle!;
    expect(c.center, const Offset(50, 50));
    expect(c.radius, closeTo(10, 1e-9));
  });

  test('three points: the circle through them, none for points on a line', () {
    var a = arc(ArcMode.threePoints, const Offset(10, 0));
    expect(a.complete, isFalse);
    a = a.addAnchor(const Offset(0, 10)).addAnchor(const Offset(-10, 0));
    final c = a.circle!;
    expect((c.center - Offset.zero).distance, lessThan(1e-9));
    expect(c.radius, closeTo(10, 1e-9));

    final line = arc(ArcMode.threePoints, Offset.zero).addAnchor(const Offset(5, 5)).addAnchor(const Offset(10, 10));
    expect(line.circle, isNull);
  });

  test('sweeping follows the pen past half a turn and stops at a full one', () {
    var a = centred().beginSweep(const Offset(70, 50)); // angle 0, pen off the circle
    // round in steps (y down: increasing angle is clockwise on screen)
    for (var i = 1; i <= 30; i++) {
      final t = i * pi / 10;
      a = a.sweepTo(const Offset(50, 50) + Offset(cos(t), sin(t)) * 12);
    }
    expect(a.sweep, closeTo(2 * pi, 1e-9));
    expect(a.length, closeTo(2 * pi * 10, 1e-6));

    var back = centred().beginSweep(const Offset(60, 50));
    for (var i = 1; i <= 7; i++) {
      final t = -i * pi / 6;
      back = back.sweepTo(const Offset(50, 50) + Offset(cos(t), sin(t)) * 10);
    }
    expect(back.sweep, closeTo(-7 * pi / 6, 1e-9));
  });

  test('the points lie on the circle, from start to end', () {
    final a = centred().beginSweep(const Offset(60, 50)).sweepTo(const Offset(50, 60));
    final pts = a.points();
    expect((pts.first - const Offset(60, 50)).distance, lessThan(1e-9));
    expect((pts.last - const Offset(50, 60)).distance, lessThan(1e-9));
    for (final p in pts) {
      expect((p - const Offset(50, 50)).distance, closeTo(10, 1e-9));
    }
    expect(a.toStroke().points.length, pts.length);
  });

  test('arc ends snap to a defining point on the circle', () {
    final a = arc(ArcMode.threePoints, const Offset(10, 0)).addAnchor(const Offset(0, 10)).addAnchor(const Offset(-10, 0));
    // start just off the first point
    final s = a.beginSweep(Offset(10 * cos(0.1), 10 * sin(0.1)));
    expect(s.startAngle, closeTo(0, 1e-9));
    final e = s.sweepTo(Offset(10 * cos(pi / 2 + 0.05), 10 * sin(pi / 2 + 0.05)));
    expect(s.startAngle! + e.sweep, closeTo(pi / 2, 1e-9));
  });

  test('dragging the start keeps the end; dragging a defining point keeps the angles', () {
    final a = centred().beginSweep(const Offset(60, 50)).sweepTo(const Offset(50, 60)); // 0 .. pi/2
    final moved = a.drag(ArcHandle.start, before: a, from: const Offset(60, 50), pos: const Offset(50, 40)); // to -pi/2
    expect(moved.startAngle, closeTo(-pi / 2, 1e-9));
    expect(moved.startAngle! + moved.sweep, closeTo(pi / 2, 1e-9));

    final bigger = a.drag(ArcHandle.p1, before: a, from: const Offset(60, 50), pos: const Offset(70, 50));
    expect(bigger.circle!.radius, closeTo(20, 1e-9));
    expect(bigger.startAngle, a.startAngle);
    expect(bigger.sweep, a.sweep);
    // on the grid
    final snapped = a.drag(ArcHandle.p0, before: a, from: const Offset(50, 50), pos: const Offset(52.2, 48.9), grid: 5);
    expect(snapped.anchors[0], const Offset(50, 50));
  });

  test('handles hit the closest, arc ends before defining points under them', () {
    final a = centred().beginSweep(const Offset(60, 50)).sweepTo(const Offset(50, 60));
    expect(a.hit(const Offset(60.5, 50), 3), ArcHandle.start); // start lies on p1
    expect(a.hit(const Offset(50, 51), 3), ArcHandle.p0);
    expect(a.hit(const Offset(80, 80), 3), isNull);
    // the point on the circle is no handle once the circle is complete: strokes there draw
    expect(centred().hit(const Offset(60, 50), 3), isNull);
    final three = arc(ArcMode.threePoints, const Offset(10, 0)).addAnchor(const Offset(0, 10));
    expect(three.hit(const Offset(10, 0), 3), ArcHandle.p0); // still placing: points can be moved
    expect(three.addAnchor(const Offset(-10, 0)).hit(const Offset(10, 0), 3), isNull);
    expect(a.nearCircle(const Offset(50, 38), 3), isTrue);
    expect(a.nearCircle(const Offset(50, 50), 3), isFalse);
  });

  test('the tool remembers the arc mode', () {
    final tool = LineTool(line: LineType.arc, arcMode: ArcMode.threePoints);
    final back = LineTool.fromJson(tool.toJson());
    expect(back.line, LineType.arc);
    expect(back.arcMode, ArcMode.threePoints);
    expect(LineTool.fromJson({...LineTool().toJson()}..remove('arcMode')).arcMode, ArcMode.center);
  });
}
