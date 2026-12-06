import 'dart:math' as math;
import 'dart:ui' show Offset;

/// SVG path data (`d` attribute) and transforms, for formats stored as SVG.

/// One subpath of a path: its start and segments, in absolute coordinates.
class SvgSubpath {
  SvgSubpath(this.start);

  final Offset start;

  /// Segments in order. A line has only [SvgSegment.end]; quadratic and cubic curves have their
  /// control points too.
  final List<SvgSegment> segments = [];

  bool closed = false;

  /// Whether any segment is a curve.
  bool get hasCurves => segments.any((s) => s.controls.isNotEmpty);

  /// The start and every segment's end point (control points left out).
  List<Offset> get vertices => [start, for (final s in segments) s.end];

  /// The subpath as a polyline: curves sampled at [curveSteps] points each.
  List<Offset> flatten({int curveSteps = 8}) {
    final out = [start];
    for (final s in segments) {
      final p0 = out.last;
      switch (s.controls) {
        case []:
          out.add(s.end);
        case [final c]:
          for (var i = 1; i <= curveSteps; i++) {
            final t = i / curveSteps, u = 1 - t;
            out.add(p0 * (u * u) + c * (2 * u * t) + s.end * (t * t));
          }
        case [final c1, final c2]:
          for (var i = 1; i <= curveSteps; i++) {
            final t = i / curveSteps, u = 1 - t;
            out.add(p0 * (u * u * u) + c1 * (3 * u * u * t) + c2 * (3 * u * t * t) + s.end * (t * t * t));
          }
      }
    }
    if (closed && out.length > 1 && out.last != start) out.add(start);
    return out;
  }
}

class SvgSegment {
  const SvgSegment(this.end, [this.controls = const []]);

  final Offset end;
  final List<Offset> controls;
}

/// Thrown for path data this parser can't read (arcs, malformed numbers).
class SvgPathException implements Exception {
  SvgPathException(this.message);

  final String message;

  @override
  String toString() => 'SvgPathException: $message';
}

final _token = RegExp(r'[MmLlHhVvCcSsQqTtZzAa]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?');

/// Parses SVG path data into subpaths. Supports M, L, H, V, C, S, Q, T, Z (absolute and
/// relative); throws an [SvgPathException] for arcs (A) and malformed data.
List<SvgSubpath> parseSvgPath(String d) {
  final tokens = [for (final m in _token.allMatches(d)) m.group(0)!];
  final subpaths = <SvgSubpath>[];
  var i = 0;
  var command = '';
  var current = Offset.zero;
  Offset? lastControl; // reflected by S / T
  SvgSubpath? sub;

  bool isCommand(String t) => t.length == 1 && RegExp(r'[A-Za-z]').hasMatch(t);
  double number() {
    if (i >= tokens.length || isCommand(tokens[i])) throw SvgPathException('number expected in "$d"');
    return double.parse(tokens[i++]);
  }

  Offset point(bool relative) {
    final x = number(), y = number();
    return relative ? current + Offset(x, y) : Offset(x, y);
  }

  SvgSubpath ensureSub() => sub ??= (subpaths..add(SvgSubpath(current))).last;

  while (i < tokens.length) {
    if (isCommand(tokens[i])) {
      command = tokens[i++];
    } else if (command.isEmpty) {
      throw SvgPathException('path data must start with a command: "$d"');
    }
    final relative = command == command.toLowerCase();
    switch (command.toUpperCase()) {
      case 'M':
        current = point(relative);
        final started = SvgSubpath(current);
        sub = started;
        subpaths.add(started);
        lastControl = null;
        // Further coordinate pairs after M are implicit line-tos.
        command = relative ? 'l' : 'L';
      case 'L':
        current = point(relative);
        ensureSub().segments.add(SvgSegment(current));
        lastControl = null;
      case 'H':
        final x = number();
        current = Offset(relative ? current.dx + x : x, current.dy);
        ensureSub().segments.add(SvgSegment(current));
        lastControl = null;
      case 'V':
        final y = number();
        current = Offset(current.dx, relative ? current.dy + y : y);
        ensureSub().segments.add(SvgSegment(current));
        lastControl = null;
      case 'C':
        final c1 = point(relative), c2 = point(relative), end = point(relative);
        ensureSub().segments.add(SvgSegment(end, [c1, c2]));
        current = end;
        lastControl = c2;
      case 'S':
        final c1 = lastControl == null ? current : current * 2 - lastControl;
        final c2 = point(relative), end = point(relative);
        ensureSub().segments.add(SvgSegment(end, [c1, c2]));
        current = end;
        lastControl = c2;
      case 'Q':
        final c = point(relative), end = point(relative);
        ensureSub().segments.add(SvgSegment(end, [c]));
        current = end;
        lastControl = c;
      case 'T':
        final c = lastControl == null ? current : current * 2 - lastControl;
        final end = point(relative);
        ensureSub().segments.add(SvgSegment(end, [c]));
        current = end;
        lastControl = c;
      case 'Z':
        if (sub case final open?) {
          open.closed = true;
          current = open.start;
        }
        sub = null;
        lastControl = null;
        command = '';
      default:
        throw SvgPathException('unsupported path command $command');
    }
  }
  return subpaths;
}

/// A 2D affine transform `[a c e; b d f]`, as SVG's `matrix(a b c d e f)`.
class SvgTransform {
  const SvgTransform(this.a, this.b, this.c, this.d, this.e, this.f);

  static const identity = SvgTransform(1, 0, 0, 1, 0, 0);

  final double a, b, c, d, e, f;

  Offset apply(Offset p) => Offset(a * p.dx + c * p.dy + e, b * p.dx + d * p.dy + f);

  /// This transform after [inner] (inner is applied first).
  SvgTransform operator *(SvgTransform inner) => SvgTransform(
        a * inner.a + c * inner.b,
        b * inner.a + d * inner.b,
        a * inner.c + c * inner.d,
        b * inner.c + d * inner.d,
        a * inner.e + c * inner.f + e,
        b * inner.e + d * inner.f + f,
      );

  /// How lengths scale (the square root of the determinant's magnitude).
  double get scale => math.sqrt((a * d - b * c).abs());

  /// Whether the transform rotates or skews.
  bool get rotates => b.abs() > 1e-9 || c.abs() > 1e-9;

  static final _function = RegExp(r'(matrix|translate|scale|rotate)\s*\(([^)]*)\)');
  static final _number = RegExp(r'[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?');

  /// Parses a `transform` attribute (matrix, translate, scale, rotate; applied right to left).
  /// Unknown functions (skewX, skewY) are ignored.
  static SvgTransform parse(String? value) {
    if (value == null || value.trim().isEmpty) return identity;
    var result = identity;
    for (final m in _function.allMatches(value)) {
      final n = [for (final x in _number.allMatches(m.group(2)!)) double.parse(x.group(0)!)];
      final SvgTransform t = switch ((m.group(1), n)) {
        ('matrix', [final a, final b, final c, final d, final e, final f]) => SvgTransform(a, b, c, d, e, f),
        ('translate', [final x]) => SvgTransform(1, 0, 0, 1, x, 0),
        ('translate', [final x, final y]) => SvgTransform(1, 0, 0, 1, x, y),
        ('scale', [final s]) => SvgTransform(s, 0, 0, s, 0, 0),
        ('scale', [final sx, final sy]) => SvgTransform(sx, 0, 0, sy, 0, 0),
        ('rotate', [final deg]) => _rotation(deg),
        ('rotate', [final deg, final cx, final cy]) =>
          SvgTransform(1, 0, 0, 1, cx, cy) * _rotation(deg) * SvgTransform(1, 0, 0, 1, -cx, -cy),
        _ => identity,
      };
      result = result * t;
    }
    return result;
  }

  static SvgTransform _rotation(double degrees) {
    final r = degrees * math.pi / 180;
    return SvgTransform(math.cos(r), math.sin(r), -math.sin(r), math.cos(r), 0, 0);
  }
}

/// Parses an SVG colour: `#RGB`, `#RRGGBB`, or `#AARRGGBB` when [eightDigitsAlphaFirst] (the
/// form some apps use outside of SVG attributes), else `#RRGGBBAA`; `none` and unknown values
/// give null. Returns ARGB.
int? parseSvgColor(String? value, {bool eightDigitsAlphaFirst = false}) {
  if (value == null) return null;
  final v = value.trim();
  if (!v.startsWith('#')) {
    return switch (v.toLowerCase()) {
      'black' => 0xFF000000,
      'white' => 0xFFFFFFFF,
      'red' => 0xFFFF0000,
      'green' => 0xFF008000,
      'blue' => 0xFF0000FF,
      _ => null,
    };
  }
  final hex = v.substring(1);
  final n = int.tryParse(hex, radix: 16);
  if (n == null) return null;
  switch (hex.length) {
    case 3:
      final r = (n >> 8) & 0xF, g = (n >> 4) & 0xF, b = n & 0xF;
      return 0xFF000000 | (r * 17) << 16 | (g * 17) << 8 | b * 17;
    case 6:
      return 0xFF000000 | n;
    case 8:
      return eightDigitsAlphaFirst ? n : ((n & 0xFF) << 24) | (n >> 8);
  }
  return null;
}
