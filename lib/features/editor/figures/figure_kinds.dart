import 'dart:math' as math;
import 'dart:ui';

import '../../../l10n/app_localizations.dart';

/// How strong a line of a figure is drawn: fine grid, decade / major grid, axes and frames.
enum FigureLineWeight { minor, major, axis }

/// A polyline of a figure in the figure's own coordinates (mm, origin at its top-left corner).
class FigureLine {
  final List<Offset> points;
  final FigureLineWeight weight;

  const FigureLine(this.points, this.weight);
}

/// A text of a figure: [text] placed so that the point [anchor] of its box (-1..1 on each axis,
/// like [Alignment]) lies at [at].
class FigureLabel {
  final Offset at;
  final String text;
  final Offset anchor;

  const FigureLabel(this.at, this.text, [this.anchor = Offset.zero]);
}

/// What a figure draws: lines and labels, in the figure's coordinates.
class FigureDrawing {
  final List<FigureLine> lines;
  final List<FigureLabel> labels;

  const FigureDrawing(this.lines, this.labels);
}

enum FigureParamType { number, integer, toggle }

/// One adjustable parameter of a figure kind (shown in the parameter dialog).
class FigureParam {
  final String key;
  final FigureParamType type;
  final String Function(AppLocalizations l) label;
  final double? min;
  final double? max;

  const FigureParam(this.key, this.type, this.label, {this.min, this.max});
}

/// The parameters of a figure, read with defaults (stored as JSON, so numbers may come back as int).
extension FigureParams on Map<String, dynamic> {
  double d(String key, double fallback) => (this[key] as num?)?.toDouble() ?? fallback;
  int i(String key, int fallback) => (this[key] as num?)?.round() ?? fallback;
  bool b(String key, bool fallback) => this[key] is bool ? this[key] as bool : fallback;
}

/// A kind of figure: what it draws from its size and parameters. Figures are generic page
/// elements ([FigureModel]); a kind gives one its look. New kinds (a function plotter, say) are
/// added to [FigureKinds.all].
abstract class FigureKind {
  const FigureKind();

  /// Stored in the file; never change it.
  String get id;

  Map<String, dynamic> get defaultParams;

  List<FigureParam> get params;

  /// Width / height the figure keeps (scaling changes both), or null if it can be stretched.
  double? get aspect => null;

  FigureDrawing draw(Size size, Map<String, dynamic> params);
}

abstract final class FigureKinds {
  static const List<FigureKind> all = [
    AxesFigure(),
    SemiLogFigure(),
    LogLogFigure(),
    BodeFigure(),
    PolarFigure(),
    ComplexPlaneFigure(),
    NumberLineFigure(),
    SmithChartFigure(),
  ];

  static FigureKind? byID(String id) {
    for (final kind in all) {
      if (kind.id == id) return kind;
    }
    return null;
  }
}

// ---------------------------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------------------------

/// Label size (mm).
const double figureLabelSize = 2.2;

/// Room for labels: left of a plot (y values) and below it (x values), in mm.
const double _labelsLeft = 8;
const double _labelsBelow = 4.5;

/// Values from [min] to [max] in steps of [step] (multiples of the step), at most 400.
List<double> _ticks(double min, double max, double step) {
  if (!(step > 0) || !(max > min)) return const [];
  final first = (min / step - 1e-9).ceil();
  final result = <double>[];
  for (var k = first; result.length < 400; k++) {
    final v = k * step;
    if (v > max + step * 1e-9) break;
    result.add(v.abs() < step * 1e-9 ? 0 : v);
  }
  return result;
}

/// A number without needless digits: 2, 0.5, -1.25.
String formatFigureNumber(double v) {
  if (v.abs() < 1e-12) return '0';
  var s = v.toStringAsFixed(4);
  if (s.contains('.')) s = s.replaceFirst(RegExp(r'\.?0+$'), '');
  return s == '-0' ? '0' : s;
}

/// 10^[exponent] with an SI prefix: 100m, 1, 10, 1k, 100M.
String formatPowerOfTen(int exponent) {
  const prefixes = {-12: 'p', -9: 'n', -6: 'µ', -3: 'm', 0: '', 3: 'k', 6: 'M', 9: 'G', 12: 'T'};
  final group = (exponent / 3).floor() * 3;
  final prefix = prefixes[group];
  if (prefix == null) return '1e$exponent';
  final mantissa = math.pow(10, exponent - group).round();
  return '$mantissa$prefix';
}

/// An arrow head at [tip] pointing along [direction] (unit vector).
FigureLine _arrowHead(Offset tip, Offset direction, {double length = 1.6, double width = 0.8}) {
  final normal = Offset(-direction.dy, direction.dx);
  final base = tip - direction * length;
  return FigureLine([base + normal * width, tip, base - normal * width], FigureLineWeight.axis);
}

/// Points of a circle (or an arc from [from] to [to], radians, counter-clockwise in math terms,
/// i.e. y up) around [center] in figure coordinates (y down).
List<Offset> _arc(Offset center, double radius, {double from = 0, double to = 2 * math.pi, double maxStep = 0.6}) {
  final sweep = to - from;
  final steps = math.max(8, (sweep.abs() * radius / maxStep).ceil()).clamp(8, 720);
  return [
    for (var k = 0; k <= steps; k++)
      center + Offset(math.cos(from + sweep * k / steps), -math.sin(from + sweep * k / steps)) * radius,
  ];
}

/// A linear axis grid inside [plot]: lines at the ticks of [min]..[max] (vertical lines if
/// [vertical]), labels below or left of the plot.
void _linearGrid(Rect plot, double min, double max, double step, {required bool vertical, required bool grid, required bool labels,
    required List<FigureLine> lines, required List<FigureLabel> texts, String unit = ''}) {
  if (!(max > min)) return;
  for (final v in _ticks(min, max, step)) {
    final t = (v - min) / (max - min);
    if (vertical) {
      final x = plot.left + t * plot.width;
      if (grid) lines.add(FigureLine([Offset(x, plot.top), Offset(x, plot.bottom)], FigureLineWeight.minor));
      if (labels) texts.add(FigureLabel(Offset(x, plot.bottom + 0.8), '${formatFigureNumber(v)}$unit', const Offset(0, -1)));
    } else {
      final y = plot.bottom - t * plot.height;
      if (grid) lines.add(FigureLine([Offset(plot.left, y), Offset(plot.right, y)], FigureLineWeight.minor));
      if (labels) texts.add(FigureLabel(Offset(plot.left - 0.8, y), '${formatFigureNumber(v)}$unit', const Offset(1, 0)));
    }
  }
}

/// A logarithmic grid inside [plot]: [decades] decades from 10^[startExp], lines at 1..9 of each
/// decade (decades stronger), decade labels below or left of the plot.
void _logGrid(Rect plot, int startExp, int decades, {required bool vertical, required bool labels,
    required List<FigureLine> lines, required List<FigureLabel> texts}) {
  if (decades < 1) return;
  for (var d = 0; d <= decades; d++) {
    for (var k = 1; k <= 9; k++) {
      if (d == decades && k > 1) break;
      final t = (d + math.log(k) / math.ln10) / decades;
      final weight = k == 1 ? FigureLineWeight.major : FigureLineWeight.minor;
      if (vertical) {
        final x = plot.left + t * plot.width;
        lines.add(FigureLine([Offset(x, plot.top), Offset(x, plot.bottom)], weight));
        if (labels && k == 1) texts.add(FigureLabel(Offset(x, plot.bottom + 0.8), formatPowerOfTen(startExp + d), const Offset(0, -1)));
      } else {
        final y = plot.bottom - t * plot.height;
        lines.add(FigureLine([Offset(plot.left, y), Offset(plot.right, y)], weight));
        if (labels && k == 1) texts.add(FigureLabel(Offset(plot.left - 0.8, y), formatPowerOfTen(startExp + d), const Offset(1, 0)));
      }
    }
  }
}

FigureLine _frame(Rect r) =>
    FigureLine([r.topLeft, r.topRight, r.bottomRight, r.bottomLeft, r.topLeft], FigureLineWeight.axis);

// ---------------------------------------------------------------------------------------------
// Kinds
// ---------------------------------------------------------------------------------------------

/// x/y axes, optionally with a grid; the axes cross at 0 if it is in range, else at the edge.
class AxesFigure extends FigureKind {
  const AxesFigure();

  @override
  String get id => 'axes';

  @override
  Map<String, dynamic> get defaultParams =>
      {'xMin': -5.0, 'xMax': 5.0, 'xStep': 1.0, 'yMin': -4.0, 'yMax': 4.0, 'yStep': 1.0, 'grid': true, 'labels': true};

  @override
  List<FigureParam> get params => [
        FigureParam('xMin', FigureParamType.number, (l) => l.figure_x_from),
        FigureParam('xMax', FigureParamType.number, (l) => l.figure_x_to),
        FigureParam('xStep', FigureParamType.number, (l) => l.figure_x_step, min: 0),
        FigureParam('yMin', FigureParamType.number, (l) => l.figure_y_from),
        FigureParam('yMax', FigureParamType.number, (l) => l.figure_y_to),
        FigureParam('yStep', FigureParamType.number, (l) => l.figure_y_step, min: 0),
        FigureParam('grid', FigureParamType.toggle, (l) => l.figure_grid),
        FigureParam('labels', FigureParamType.toggle, (l) => l.figure_labels),
      ];

  @override
  FigureDrawing draw(Size size, Map<String, dynamic> p) => drawAxes(size,
      xMin: p.d('xMin', -5), xMax: p.d('xMax', 5), xStep: p.d('xStep', 1),
      yMin: p.d('yMin', -4), yMax: p.d('yMax', 4), yStep: p.d('yStep', 1),
      grid: p.b('grid', true), labels: p.b('labels', true));

  /// Shared with [ComplexPlaneFigure]. [extra] draws more lines given the value-to-figure mapping.
  static FigureDrawing drawAxes(Size size, {required double xMin, required double xMax, required double xStep,
      required double yMin, required double yMax, required double yStep, required bool grid, required bool labels,
      String xName = 'x', String yName = 'y', void Function(Offset Function(double x, double y) map, List<FigureLine> lines)? extra}) {
    final lines = <FigureLine>[];
    final texts = <FigureLabel>[];
    if (!(xMax > xMin) || !(yMax > yMin)) return FigureDrawing([_frame(Offset.zero & size)], const []);
    final yAxisAtEdge = !(xMin <= 0 && xMax >= 0);
    final xAxisAtEdge = !(yMin <= 0 && yMax >= 0);
    final plot = Rect.fromLTRB(labels && yAxisAtEdge ? _labelsLeft : 1, 4, size.width - 4, size.height - (labels && xAxisAtEdge ? _labelsBelow : 1));
    if (plot.width <= 0 || plot.height <= 0) return FigureDrawing([_frame(Offset.zero & size)], const []);
    Offset map(double x, double y) => Offset(plot.left + (x - xMin) / (xMax - xMin) * plot.width, plot.bottom - (y - yMin) / (yMax - yMin) * plot.height);

    final axisY = xAxisAtEdge ? plot.bottom : map(0, 0).dy;
    final axisX = yAxisAtEdge ? plot.left : map(0, 0).dx;
    if (grid) {
      for (final x in _ticks(xMin, xMax, xStep)) {
        lines.add(FigureLine([map(x, yMin), map(x, yMax)], FigureLineWeight.minor));
      }
      for (final y in _ticks(yMin, yMax, yStep)) {
        lines.add(FigureLine([map(xMin, y), map(xMax, y)], FigureLineWeight.minor));
      }
    }
    extra?.call(map, lines);
    // axes with arrows past the plot
    lines.add(FigureLine([Offset(plot.left - (yAxisAtEdge ? 0 : 1), axisY), Offset(plot.right + 3, axisY)], FigureLineWeight.axis));
    lines.add(_arrowHead(Offset(plot.right + 3, axisY), const Offset(1, 0)));
    lines.add(FigureLine([Offset(axisX, plot.bottom + (xAxisAtEdge ? 0 : 1)), Offset(axisX, plot.top - 3)], FigureLineWeight.axis));
    lines.add(_arrowHead(Offset(axisX, plot.top - 3), const Offset(0, -1)));
    texts.add(FigureLabel(Offset(plot.right + 3, axisY - 1.2), xName, const Offset(1, 1)));
    texts.add(FigureLabel(Offset(axisX + 1.2, plot.top - 3), yName, const Offset(-1, -1)));
    // ticks and their values
    for (final x in _ticks(xMin, xMax, xStep)) {
      final px = map(x, 0).dx;
      lines.add(FigureLine([Offset(px, axisY - 0.6), Offset(px, axisY + 0.6)], FigureLineWeight.axis));
      if (labels && !(x == 0 && !yAxisAtEdge)) texts.add(FigureLabel(Offset(px, axisY + 0.9), formatFigureNumber(x), const Offset(0, -1)));
    }
    for (final y in _ticks(yMin, yMax, yStep)) {
      final py = map(0, y).dy;
      lines.add(FigureLine([Offset(axisX - 0.6, py), Offset(axisX + 0.6, py)], FigureLineWeight.axis));
      if (labels && !(y == 0 && !xAxisAtEdge)) texts.add(FigureLabel(Offset(axisX - 0.9, py), formatFigureNumber(y), const Offset(1, 0)));
    }
    if (labels && !xAxisAtEdge && !yAxisAtEdge) texts.add(FigureLabel(Offset(axisX - 0.9, axisY + 0.9), '0', const Offset(1, -1)));
    return FigureDrawing(lines, texts);
  }
}

/// Semi-logarithmic grid: logarithmic x (decades), linear y.
class SemiLogFigure extends FigureKind {
  const SemiLogFigure();

  @override
  String get id => 'semilog';

  @override
  Map<String, dynamic> get defaultParams => {'xStartExp': 0, 'xDecades': 3, 'yMin': 0.0, 'yMax': 10.0, 'yStep': 1.0, 'labels': true};

  @override
  List<FigureParam> get params => [
        FigureParam('xStartExp', FigureParamType.integer, (l) => l.figure_x_start_exp, min: -12, max: 12),
        FigureParam('xDecades', FigureParamType.integer, (l) => l.figure_x_decades, min: 1, max: 12),
        FigureParam('yMin', FigureParamType.number, (l) => l.figure_y_from),
        FigureParam('yMax', FigureParamType.number, (l) => l.figure_y_to),
        FigureParam('yStep', FigureParamType.number, (l) => l.figure_y_step, min: 0),
        FigureParam('labels', FigureParamType.toggle, (l) => l.figure_labels),
      ];

  @override
  FigureDrawing draw(Size size, Map<String, dynamic> p) {
    final labels = p.b('labels', true);
    final plot = Rect.fromLTRB(labels ? _labelsLeft : 0.5, labels ? 1.5 : 0.5, size.width - (labels ? 2 : 0.5), size.height - (labels ? _labelsBelow : 0.5));
    final lines = <FigureLine>[];
    final texts = <FigureLabel>[];
    if (plot.width > 0 && plot.height > 0) {
      _logGrid(plot, p.i('xStartExp', 0), p.i('xDecades', 3), vertical: true, labels: labels, lines: lines, texts: texts);
      _linearGrid(plot, p.d('yMin', 0), p.d('yMax', 10), p.d('yStep', 1), vertical: false, grid: true, labels: labels, lines: lines, texts: texts);
      lines.add(_frame(plot));
    }
    return FigureDrawing(lines, texts);
  }
}

/// Logarithmic x and y.
class LogLogFigure extends FigureKind {
  const LogLogFigure();

  @override
  String get id => 'loglog';

  @override
  Map<String, dynamic> get defaultParams => {'xStartExp': 0, 'xDecades': 3, 'yStartExp': 0, 'yDecades': 2, 'labels': true};

  @override
  List<FigureParam> get params => [
        FigureParam('xStartExp', FigureParamType.integer, (l) => l.figure_x_start_exp, min: -12, max: 12),
        FigureParam('xDecades', FigureParamType.integer, (l) => l.figure_x_decades, min: 1, max: 12),
        FigureParam('yStartExp', FigureParamType.integer, (l) => l.figure_y_start_exp, min: -12, max: 12),
        FigureParam('yDecades', FigureParamType.integer, (l) => l.figure_y_decades, min: 1, max: 12),
        FigureParam('labels', FigureParamType.toggle, (l) => l.figure_labels),
      ];

  @override
  FigureDrawing draw(Size size, Map<String, dynamic> p) {
    final labels = p.b('labels', true);
    final plot = Rect.fromLTRB(labels ? _labelsLeft : 0.5, labels ? 1.5 : 0.5, size.width - (labels ? 2 : 0.5), size.height - (labels ? _labelsBelow : 0.5));
    final lines = <FigureLine>[];
    final texts = <FigureLabel>[];
    if (plot.width > 0 && plot.height > 0) {
      _logGrid(plot, p.i('xStartExp', 0), p.i('xDecades', 3), vertical: true, labels: labels, lines: lines, texts: texts);
      _logGrid(plot, p.i('yStartExp', 0), p.i('yDecades', 2), vertical: false, labels: labels, lines: lines, texts: texts);
      lines.add(_frame(plot));
    }
    return FigureDrawing(lines, texts);
  }
}

/// Bode diagram: magnitude (dB) above phase (°), both over logarithmic frequency.
class BodeFigure extends FigureKind {
  const BodeFigure();

  @override
  String get id => 'bode';

  @override
  Map<String, dynamic> get defaultParams => {
        'xStartExp': 0, 'xDecades': 4,
        'magMin': -60.0, 'magMax': 20.0, 'magStep': 20.0,
        'phaseMin': -180.0, 'phaseMax': 0.0, 'phaseStep': 45.0,
        'labels': true,
      };

  @override
  List<FigureParam> get params => [
        FigureParam('xStartExp', FigureParamType.integer, (l) => l.figure_x_start_exp, min: -12, max: 12),
        FigureParam('xDecades', FigureParamType.integer, (l) => l.figure_x_decades, min: 1, max: 12),
        FigureParam('magMin', FigureParamType.number, (l) => l.figure_mag_from),
        FigureParam('magMax', FigureParamType.number, (l) => l.figure_mag_to),
        FigureParam('magStep', FigureParamType.number, (l) => l.figure_mag_step, min: 0),
        FigureParam('phaseMin', FigureParamType.number, (l) => l.figure_phase_from),
        FigureParam('phaseMax', FigureParamType.number, (l) => l.figure_phase_to),
        FigureParam('phaseStep', FigureParamType.number, (l) => l.figure_phase_step, min: 0),
        FigureParam('labels', FigureParamType.toggle, (l) => l.figure_labels),
      ];

  @override
  FigureDrawing draw(Size size, Map<String, dynamic> p) {
    final labels = p.b('labels', true);
    final lines = <FigureLine>[];
    final texts = <FigureLabel>[];
    final left = labels ? _labelsLeft + 2 : 0.5;
    const gap = 6.0;
    final bottom = size.height - (labels ? _labelsBelow : 0.5);
    final top = labels ? 1.5 : 0.5;
    final panel = (bottom - top - gap) / 2;
    if (panel <= 0 || size.width - left - 2 <= 0) return const FigureDrawing([], []);
    final magnitude = Rect.fromLTWH(left, top, size.width - left - 2, panel);
    final phase = Rect.fromLTWH(left, magnitude.bottom + gap, magnitude.width, panel);
    final start = p.i('xStartExp', 0), decades = p.i('xDecades', 4);
    // frequency labels only under the lower panel
    _logGrid(magnitude, start, decades, vertical: true, labels: false, lines: lines, texts: texts);
    _logGrid(phase, start, decades, vertical: true, labels: labels, lines: lines, texts: texts);
    _linearGrid(magnitude, p.d('magMin', -60), p.d('magMax', 20), p.d('magStep', 20),
        vertical: false, grid: true, labels: labels, lines: lines, texts: texts, unit: ' dB');
    _linearGrid(phase, p.d('phaseMin', -180), p.d('phaseMax', 0), p.d('phaseStep', 45),
        vertical: false, grid: true, labels: labels, lines: lines, texts: texts, unit: '°');
    lines.add(_frame(magnitude));
    lines.add(_frame(phase));
    return FigureDrawing(lines, texts);
  }
}

/// Polar grid: rings and rays, round.
class PolarFigure extends FigureKind {
  const PolarFigure();

  @override
  String get id => 'polar';

  @override
  double? get aspect => 1;

  @override
  Map<String, dynamic> get defaultParams => {'rings': 5, 'rMax': 1.0, 'angleStep': 30.0, 'labels': true};

  @override
  List<FigureParam> get params => [
        FigureParam('rings', FigureParamType.integer, (l) => l.figure_rings, min: 1, max: 40),
        FigureParam('rMax', FigureParamType.number, (l) => l.figure_radius, min: 0),
        FigureParam('angleStep', FigureParamType.number, (l) => l.figure_angle_step, min: 1, max: 180),
        FigureParam('labels', FigureParamType.toggle, (l) => l.figure_labels),
      ];

  @override
  FigureDrawing draw(Size size, Map<String, dynamic> p) {
    final labels = p.b('labels', true);
    final center = size.center(Offset.zero);
    final radius = math.min(size.width, size.height) / 2 - (labels ? 5 : 0.5);
    if (radius <= 0) return const FigureDrawing([], []);
    final rings = p.i('rings', 5).clamp(1, 40);
    final rMax = p.d('rMax', 1);
    final step = p.d('angleStep', 30).clamp(1, 180).toDouble();
    final lines = <FigureLine>[];
    final texts = <FigureLabel>[];
    for (var k = 1; k <= rings; k++) {
      final r = radius * k / rings;
      lines.add(FigureLine(_arc(center, r), k == rings ? FigureLineWeight.axis : FigureLineWeight.minor));
      if (labels && k < rings) texts.add(FigureLabel(center + Offset(r + 0.4, 0.4), formatFigureNumber(rMax * k / rings), const Offset(-1, -1)));
    }
    for (var a = 0.0; a < 360 - 1e-6; a += step) {
      final rad = a * math.pi / 180;
      final dir = Offset(math.cos(rad), -math.sin(rad));
      final major = (a % 90).abs() < 1e-6;
      lines.add(FigureLine([center, center + dir * radius], major ? FigureLineWeight.major : FigureLineWeight.minor));
      if (labels) texts.add(FigureLabel(center + dir * (radius + 1), '${formatFigureNumber(a)}°', -dir));
    }
    return FigureDrawing(lines, texts);
  }
}

/// The complex plane for poles and zeros (s-plane), with the unit circle for the z-plane.
class ComplexPlaneFigure extends FigureKind {
  const ComplexPlaneFigure();

  @override
  String get id => 'complexPlane';

  @override
  double? get aspect => 1;

  @override
  Map<String, dynamic> get defaultParams => {'range': 2.0, 'step': 0.5, 'unitCircle': true, 'grid': true, 'labels': true};

  @override
  List<FigureParam> get params => [
        FigureParam('range', FigureParamType.number, (l) => l.figure_range, min: 0),
        FigureParam('step', FigureParamType.number, (l) => l.figure_step, min: 0),
        FigureParam('unitCircle', FigureParamType.toggle, (l) => l.figure_unit_circle),
        FigureParam('grid', FigureParamType.toggle, (l) => l.figure_grid),
        FigureParam('labels', FigureParamType.toggle, (l) => l.figure_labels),
      ];

  @override
  FigureDrawing draw(Size size, Map<String, dynamic> p) {
    final range = p.d('range', 2).abs();
    final step = p.d('step', 0.5);
    final unitCircle = p.b('unitCircle', true);
    return AxesFigure.drawAxes(size, xMin: -range, xMax: range, xStep: step, yMin: -range, yMax: range, yStep: step,
        grid: p.b('grid', true), labels: p.b('labels', true), xName: 'Re', yName: 'Im',
        extra: unitCircle && range > 0
            ? (map, lines) {
                final c = map(0, 0);
                final r = (map(1, 0) - c).dx;
                lines.add(FigureLine(_arc(c, r), FigureLineWeight.major));
              }
            : null);
  }
}

/// A number line with ticks.
class NumberLineFigure extends FigureKind {
  const NumberLineFigure();

  @override
  String get id => 'numberLine';

  @override
  Map<String, dynamic> get defaultParams => {'min': 0.0, 'max': 10.0, 'step': 1.0, 'labels': true};

  @override
  List<FigureParam> get params => [
        FigureParam('min', FigureParamType.number, (l) => l.figure_from),
        FigureParam('max', FigureParamType.number, (l) => l.figure_to),
        FigureParam('step', FigureParamType.number, (l) => l.figure_step, min: 0),
        FigureParam('labels', FigureParamType.toggle, (l) => l.figure_labels),
      ];

  @override
  FigureDrawing draw(Size size, Map<String, dynamic> p) {
    final min = p.d('min', 0), max = p.d('max', 10), step = p.d('step', 1);
    final labels = p.b('labels', true);
    final y = labels ? size.height / 2 - 1.5 : size.height / 2;
    final left = 2.0, right = size.width - 4;
    final lines = <FigureLine>[
      FigureLine([Offset(0.5, y), Offset(size.width - 0.5, y)], FigureLineWeight.axis),
      _arrowHead(Offset(size.width - 0.5, y), const Offset(1, 0)),
    ];
    final texts = <FigureLabel>[];
    if (max > min && right > left) {
      for (final v in _ticks(min, max, step)) {
        final x = left + (v - min) / (max - min) * (right - left);
        lines.add(FigureLine([Offset(x, y - 1), Offset(x, y + 1)], FigureLineWeight.axis));
        if (labels) texts.add(FigureLabel(Offset(x, y + 1.4), formatFigureNumber(v), const Offset(0, -1)));
      }
    }
    return FigureDrawing(lines, texts);
  }
}

/// Smith chart (impedance), or inverted (admittance: mirrored).
class SmithChartFigure extends FigureKind {
  const SmithChartFigure();

  @override
  String get id => 'smith';

  @override
  double? get aspect => 1;

  @override
  Map<String, dynamic> get defaultParams => {'inverted': false, 'labels': true};

  @override
  List<FigureParam> get params => [
        FigureParam('inverted', FigureParamType.toggle, (l) => l.figure_inverted),
        FigureParam('labels', FigureParamType.toggle, (l) => l.figure_labels),
      ];

  /// Resistance circles and reactance arcs drawn (normalised values).
  static const List<double> values = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1, 1.2, 1.4, 1.6, 1.8, 2, 3, 4, 5, 10, 20];
  static final Set<double> _major = {0.2, 0.5, 1, 2, 5};

  /// Values with labels.
  static final Set<double> _labelled = {0.2, 0.5, 1, 2, 5, 10};

  @override
  FigureDrawing draw(Size size, Map<String, dynamic> p) {
    final labels = p.b('labels', true);
    final inverted = p.b('inverted', false);
    final center = size.center(Offset.zero);
    final radius = math.min(size.width, size.height) / 2 - (labels ? 5 : 0.5);
    if (radius <= 0) return const FigureDrawing([], []);
    final sign = inverted ? -1.0 : 1.0;
    // reflection coefficient Γ (u right, v up) to figure coordinates
    Offset at(double u, double v) => center + Offset(sign * u * radius, -v * radius);
    final lines = <FigureLine>[];
    final texts = <FigureLabel>[];

    lines.add(FigureLine(_arc(center, radius), FigureLineWeight.axis));
    lines.add(FigureLine([at(-1, 0), at(1, 0)], FigureLineWeight.axis));

    for (final r in values) {
      // constant resistance: centre (r/(1+r), 0), radius 1/(1+r); touches Γ = 1
      final c = r / (1 + r), rr = 1 / (1 + r);
      final points = [
        for (var k = 0; k <= 180; k++) at(c + rr * math.cos(2 * math.pi * k / 180), rr * math.sin(2 * math.pi * k / 180)),
      ];
      lines.add(FigureLine(points, _major.contains(r) ? FigureLineWeight.major : FigureLineWeight.minor));
      if (labels && _labelled.contains(r)) {
        texts.add(FigureLabel(at(c - rr, 0) + Offset(-sign * 0.3, -0.4), formatFigureNumber(r), Offset(sign, 1)));
      }
    }
    for (final x in values) {
      for (final s in const [1.0, -1.0]) {
        // constant reactance s·x: centre (1, 1/(s·x)), radius 1/x; the part inside |Γ| <= 1 runs from
        // Γ = 1 to where it meets the unit circle, at Γ = (j·s·x - 1)/(j·s·x + 1)
        final cv = 1 / (s * x), rr = 1 / x;
        final meetU = (x * x - 1) / (x * x + 1), meetV = s * 2 * x / (x * x + 1);
        final start = math.atan2(meetV - cv, meetU - 1);
        final end = math.atan2(-cv, 0); // the point Γ = 1, seen from the centre
        var sweep = end - start;
        // the shorter way round, inside the chart
        if (sweep > math.pi) sweep -= 2 * math.pi;
        if (sweep < -math.pi) sweep += 2 * math.pi;
        final steps = math.max(12, (sweep.abs() * rr * radius / 0.6).ceil()).clamp(12, 720);
        lines.add(FigureLine([
          for (var k = 0; k <= steps; k++)
            at(1 + rr * math.cos(start + sweep * k / steps), cv + rr * math.sin(start + sweep * k / steps)),
        ], _major.contains(x) ? FigureLineWeight.major : FigureLineWeight.minor));
        if (labels && _labelled.contains(x)) {
          final dir = Offset(sign * meetU, -meetV);
          final name = inverted ? (s > 0 ? '-j${formatFigureNumber(x)}' : '+j${formatFigureNumber(x)}') : (s > 0 ? '+j${formatFigureNumber(x)}' : '-j${formatFigureNumber(x)}');
          texts.add(FigureLabel(center + dir * (radius + 0.8), name, -dir));
        }
      }
    }
    if (labels) {
      texts.add(FigureLabel(at(-1, 0) + Offset(-sign * 0.8, 0), '0', Offset(sign, 0)));
      texts.add(FigureLabel(at(1, 0) + Offset(sign * 0.8, 0), '∞', Offset(-sign, 0)));
    }
    return FigureDrawing(lines, texts);
  }
}
