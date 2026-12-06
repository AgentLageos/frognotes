import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'package:frognotes/core/utils/id_generator.dart';
import 'package:frognotes/features/editor/figures/figure_kinds.dart';

/// A figure on a page: a box whose content is drawn by its [kind] from [params] (diagrams such
/// as axes, log grids or a Smith chart; later possibly function plots). Immutable (D1): changes
/// produce a new model via [copyWith].
///
/// Sizes are page units (mm). The box is [width] × [height], rotated by [rotation] about its
/// top-left corner ([position]). Lines are drawn in [color]: axes and frames solid, grid lines
/// lighter. Figures are not erasable; they are removed through a selection.
///
/// A [fixed] figure (a Smith chart filling its page) can't be moved, scaled or rotated.
class FigureModel {
  final int figureID;
  final String kind;
  final Offset position;
  final double width;
  final double height;
  final double rotation;
  final Color color;
  final bool fixed;

  /// Parameters of the [kind] (JSON values); unknown keys are kept.
  final Map<String, dynamic> params;

  FigureModel({
    required this.kind,
    required this.position,
    required this.width,
    required this.height,
    this.rotation = 0,
    this.color = defaultColor,
    this.fixed = false,
    Map<String, dynamic> params = const {},
    int? figureID,
  })  : figureID = figureID ?? IdGenerator.next(),
        params = Map.unmodifiable(params);

  /// Grey-black lines.
  static const Color defaultColor = Color(0xFF3C3C3C);

  /// Smallest side (mm).
  static const double minSide = 5;

  FigureModel copyWith({
    Offset? position,
    double? width,
    double? height,
    double? rotation,
    Color? color,
    bool? fixed,
    Map<String, dynamic>? params,
    int? figureID,
  }) =>
      FigureModel(
        kind: kind,
        position: position ?? this.position,
        width: width ?? this.width,
        height: height ?? this.height,
        rotation: rotation ?? this.rotation,
        color: color ?? this.color,
        fixed: fixed ?? this.fixed,
        params: params ?? this.params,
        figureID: figureID ?? this.figureID,
      );

  /// A copy with a new ID (copy and paste, duplicated pages).
  FigureModel copy() => copyWith(figureID: IdGenerator.next());

  Size get size => Size(width, height);

  FigureKind? get figureKind => FigureKinds.byID(kind);

  /// The corners of the box on the page (top-left, top-right, bottom-right, bottom-left).
  List<Offset> get corners {
    final c = cos(rotation), sn = sin(rotation);
    Offset turn(double x, double y) => position + Offset(x * c - y * sn, x * sn + y * c);
    return [turn(0, 0), turn(width, 0), turn(width, height), turn(0, height)];
  }

  /// Axis-aligned bounds of [corners].
  Rect get bounds {
    final points = corners;
    var r = Rect.fromPoints(points[0], points[0]);
    for (final p in points.skip(1)) {
      r = r.expandToInclude(Rect.fromPoints(p, p));
    }
    return r;
  }

  /// [point] (page coordinates) in the box's own coordinates.
  Offset toLocal(Offset point) {
    final d = point - position;
    final c = cos(rotation), sn = sin(rotation);
    return Offset(d.dx * c + d.dy * sn, -d.dx * sn + d.dy * c);
  }

  /// [point] (the box's coordinates) on the page.
  Offset toPage(Offset point) {
    final c = cos(rotation), sn = sin(rotation);
    return position + Offset(point.dx * c - point.dy * sn, point.dx * sn + point.dy * c);
  }

  bool contains(Offset point, {double slop = 0}) {
    final local = toLocal(point);
    return local.dx >= -slop && local.dy >= -slop && local.dx <= width + slop && local.dy <= height + slop;
  }

  FigureDrawing? _drawing;

  /// What the kind draws (made once per model). Empty for an unknown kind (a newer app's figure).
  FigureDrawing get drawing => _drawing ??= figureKind?.draw(size, params) ?? const FigureDrawing([], []);

  /// Line width (mm) and colour of lines of [weight].
  double lineWidth(FigureLineWeight weight) => switch (weight) {
        FigureLineWeight.minor => 0.1,
        FigureLineWeight.major => 0.18,
        FigureLineWeight.axis => 0.25,
      };

  Color lineColor(FigureLineWeight weight) => switch (weight) {
        FigureLineWeight.minor => color.withValues(alpha: color.a * 0.45),
        FigureLineWeight.major => color.withValues(alpha: color.a * 0.75),
        FigureLineWeight.axis => color,
      };

  ui.Picture? _picture;

  /// The figure in its own coordinates, recorded once per model.
  ui.Picture get picture => _picture ??= _record();

  ui.Picture _record() {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    paintContent(canvas);
    return recorder.endRecording();
  }

  /// Draws the figure's lines and labels in its own coordinates (no position or rotation).
  void paintContent(Canvas canvas, {bool lines = true, bool labels = true}) {
    final drawing = this.drawing;
    if (lines) {
      for (final weight in FigureLineWeight.values) {
        final paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = lineWidth(weight)
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = lineColor(weight)
          ..isAntiAlias = true;
        final path = Path();
        for (final line in drawing.lines) {
          if (line.weight != weight || line.points.length < 2) continue;
          path.addPolygon(line.points, false);
        }
        canvas.drawPath(path, paint);
      }
    }
    if (labels) {
      for (final label in drawing.labels) {
        final painter = TextPainter(
          text: TextSpan(text: label.text, style: TextStyle(inherit: false, fontSize: label.size, color: color, height: 1)),
          textDirection: TextDirection.ltr,
        )..layout();
        final s = painter.size;
        final offset = Offset((label.anchor.dx + 1) / 2 * s.width, (label.anchor.dy + 1) / 2 * s.height);
        if (label.rotation == 0) {
          painter.paint(canvas, label.at - offset);
        } else {
          canvas.save();
          canvas.translate(label.at.dx, label.at.dy);
          canvas.rotate(label.rotation);
          painter.paint(canvas, -offset);
          canvas.restore();
        }
        painter.dispose();
      }
    }
  }

  /// Draws the figure at its place on the page.
  void paint(Canvas canvas) {
    canvas.save();
    canvas.translate(position.dx, position.dy);
    if (rotation != 0) canvas.rotate(rotation);
    canvas.drawPicture(picture);
    canvas.restore();
  }

  /// The lines on the page (positioned and rotated), for the PDF export.
  List<({List<Offset> points, double width, Color color})> pageLines() => [
        for (final line in drawing.lines)
          if (line.points.length >= 2)
            (points: [for (final p in line.points) toPage(p)], width: lineWidth(line.weight), color: lineColor(line.weight)),
      ];

  /// Encodes the figure for a page record: u64 ID, f64 x, y, width, height, rotation, u32 colour
  /// (ARGB), u8 flags (bit 0: fixed), u32 length + kind (UTF-8), u32 length + params (JSON, UTF-8).
  Uint8List encode() {
    final kindBytes = utf8.encode(kind);
    final paramBytes = utf8.encode(jsonEncode(params));
    final length = 8 + 5 * 8 + 4 + 1 + 4 + kindBytes.length + 4 + paramBytes.length;
    final data = ByteData(length)
      ..setUint64(0, figureID, Endian.little)
      ..setFloat64(8, position.dx, Endian.little)
      ..setFloat64(16, position.dy, Endian.little)
      ..setFloat64(24, width, Endian.little)
      ..setFloat64(32, height, Endian.little)
      ..setFloat64(40, rotation, Endian.little)
      ..setUint32(48, color.toARGB32(), Endian.little)
      ..setUint8(52, fixed ? 1 : 0)
      ..setUint32(53, kindBytes.length, Endian.little);
    final bytes = data.buffer.asUint8List();
    bytes.setRange(57, 57 + kindBytes.length, kindBytes);
    var offset = 57 + kindBytes.length;
    data.setUint32(offset, paramBytes.length, Endian.little);
    offset += 4;
    bytes.setRange(offset, offset + paramBytes.length, paramBytes);
    return bytes;
  }

  /// Decodes a figure encoded by [encode] at [offset] of [data]; returns it and the offset after it.
  static (FigureModel, int) decode(ByteData data, int offset) {
    final kindLength = data.getUint32(offset + 53, Endian.little);
    var end = offset + 57;
    final kind = utf8.decode(Uint8List.sublistView(data, end, end + kindLength));
    end += kindLength;
    final paramLength = data.getUint32(end, Endian.little);
    end += 4;
    final json = utf8.decode(Uint8List.sublistView(data, end, end + paramLength));
    end += paramLength;
    Map<String, dynamic> params;
    try {
      params = Map<String, dynamic>.from(jsonDecode(json) as Map);
    } catch (_) {
      params = const {};
    }
    final figure = FigureModel(
      figureID: data.getUint64(offset, Endian.little),
      position: Offset(data.getFloat64(offset + 8, Endian.little), data.getFloat64(offset + 16, Endian.little)),
      width: data.getFloat64(offset + 24, Endian.little),
      height: data.getFloat64(offset + 32, Endian.little),
      rotation: data.getFloat64(offset + 40, Endian.little),
      color: Color(data.getUint32(offset + 48, Endian.little)),
      fixed: data.getUint8(offset + 52) & 1 != 0,
      kind: kind,
      params: params,
    );
    return (figure, end);
  }
}
