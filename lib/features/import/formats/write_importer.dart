import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/painting.dart' show Color, Offset;
import 'package:xml/xml.dart';

import '../../editor/models/page/image_model.dart';
import '../../editor/models/page/page_model.dart';
import '../../editor/models/page/page_preset.dart' show PaperSize;
import '../../editor/models/page/point.dart';
import '../../editor/models/page/stroke.dart';
import '../note_importer.dart';
import '../util/svg_path.dart';

/// Stylus Labs Write documents (`.svgz`, `.svg`).
///
/// A Write document is SVG, gzip-compressed for `.svgz`. Inside the root element (`svg` with id
/// `write-document`), every page is a nested `svg` of class `write-page`, sized in px at 150 dpi
/// (1240 px wide is 210 mm). It holds a `g` of class `write-content` with the paper
/// (`papercolor`, ruling distances `xruling` / `yruling`, `marginLeft`), a `g` of class
/// `ruleline` with the drawn ruling, and then the content:
///
/// - `<path class="write-flat-pen">`: pressure ink stored as its filled outline, a "ladder": the
///   path runs along one side of the stroke and back along the other, so point i and point
///   n-1-i are the two edges at the same input point. Their middle is the centreline, their
///   distance the width.
/// - `<path class="write-round-pen">`: the outline as one capsule per segment (`m` subpaths:
///   half circle, line, half circle, line). Line ends give the edges at both segment ends.
/// - `<path class="write-stroke-pen">`: constant width, stored as the centreline (`stroke`,
///   `stroke-width`).
/// - `<circle>` (shape tool), `<image>` with the picture as a data URI.
///
/// Strokes with `stroke-opacity` / `fill-opacity` below 1 become markers. Left out (counted):
/// chisel-pen strokes, linked pictures, custom ruling and anything else.
class WriteImporter extends NoteFormatImporter {
  const WriteImporter();

  @override
  String get formatName => 'Stylus Labs Write';

  @override
  List<String> get extensions => const ['.svgz', '.svg'];

  /// Millimetres per px: Write pages are laid out at 150 dpi.
  static const double mmPerPx = 25.4 / 150;

  /// Width of imported ruling lines in mm (Write draws them one device pixel wide).
  static const double rulingWidth = 0.2;

  @override
  ImportedNote convert(Uint8List bytes, {required String title}) {
    final XmlDocument document;
    try {
      final data = bytes.length > 2 && bytes[0] == 0x1f && bytes[1] == 0x8b ? GZipDecoder().decodeBytes(bytes) : bytes;
      document = XmlDocument.parse(utf8.decode(data, allowMalformed: true));
    } catch (e) {
      throw NoteImportException('Not a Write document: $e');
    }

    final skipped = <String, int>{};
    void skip(String kind) => skipped[kind] = (skipped[kind] ?? 0) + 1;

    final pages = <PageModel>[];
    for (final svg in document.findAllElements('svg')) {
      final content = svg.childElements.where((e) => e.localName == 'g' && _hasClass(e, 'write-content')).firstOrNull;
      if (content == null) continue;
      pages.add(_convertPage(svg, content, skip));
    }
    if (pages.isEmpty) throw NoteImportException('Not a Write document (no pages)');
    return ImportedNote(title: title, pages: pages, skipped: skipped);
  }
}

const _k = WriteImporter.mmPerPx;

bool _hasClass(XmlElement e, String name) => (e.getAttribute('class') ?? '').split(RegExp(r'\s+')).contains(name);

double? _number(String? value) {
  if (value == null) return null;
  final m = RegExp(r'^\s*([-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)').firstMatch(value);
  return m == null ? null : double.tryParse(m.group(1)!);
}

/// An attribute by local name, so `xlink:href` and `href` both work.
String? _attribute(XmlElement e, String localName) {
  for (final a in e.attributes) {
    if (a.name.local == localName) return a.value;
  }
  return null;
}

Color _color(int argb, {double opacity = 1}) {
  final c = Color(argb);
  return c.withValues(alpha: c.a * opacity.clamp(0, 1));
}

PageModel _convertPage(XmlElement svg, XmlElement content, void Function(String) skip) {
  final (width, height) = _paperSize((_number(svg.getAttribute('width')) ?? 1240) * _k,
      (_number(svg.getAttribute('height')) ?? 1755) * _k);
  final paper = parseSvgColor(content.getAttribute('papercolor')) ?? 0xFFFFFFFF;

  final strokes = <Stroke>[];
  final images = <ImageModel>[];
  XmlElement? ruling;

  void visit(XmlElement parent, SvgTransform transform) {
    for (final e in parent.childElements) {
      final t = transform * SvgTransform.parse(e.getAttribute('transform'));
      switch (e.localName) {
        case 'g' when _hasClass(e, 'ruleline'):
          ruling = e;
        case 'g' || 'a':
          visit(e, t); // bookmarks, links: their content
        case 'path':
          final converted = _convertPath(e, t);
          if (converted == null) {
            skip(_hasClass(e, 'write-chisel-pen') ? 'chisel pen' : 'path');
          } else {
            strokes.addAll(converted);
          }
        case 'circle':
          final circle = _convertCircle(e, t);
          if (circle == null) {
            skip('circle');
          } else {
            strokes.add(circle);
          }
        case 'image':
          final image = _convertImage(e, t);
          if (image == null) {
            skip('image');
          } else {
            images.add(image);
          }
        case 'rect' when (e.getAttribute('fill') ?? 'none') == 'none':
          break; // invisible link areas
        default:
          skip(e.localName);
      }
    }
  }

  visit(content, SvgTransform.identity);

  var page = PageModel(pageWidth: width, pageHeight: height, pageColor: Color(paper), strokes: strokes, images: images);
  if (ruling != null) page = _applyRuling(page, content, ruling!, skip);
  return page;
}

/// [width] x [height] snapped to a common paper size within half a millimetre (Write's A4 is
/// 1240 x 1755 px, 209.97 x 297.18 mm), so the page counts as that size; the content is not
/// scaled.
(double, double) _paperSize(double width, double height) {
  bool near(double a, double b) => (a - b).abs() < 0.5;
  for (final paper in PaperSize.all) {
    if (near(paper.width, width) && near(paper.height, height)) return (paper.width, paper.height);
    if (near(paper.height, width) && near(paper.width, height)) return (paper.height, paper.width);
  }
  return (width, height);
}

/// Write's standard ruling (`write-std-ruling`) as frognotes background lines: horizontal lines
/// every `yruling` px, vertical every `xruling` px, and the red left margin line.
PageModel _applyRuling(PageModel page, XmlElement content, XmlElement ruling, void Function(String) skip) {
  if (!_hasClass(ruling, 'write-std-ruling')) {
    skip('ruling');
    return page;
  }
  final x = _number(content.getAttribute('xruling')) ?? 0, y = _number(content.getAttribute('yruling')) ?? 0;
  final color = _color(parseSvgColor(ruling.getAttribute('stroke')) ?? 0xFF0000FF,
      opacity: _number(ruling.getAttribute('stroke-opacity')) ?? 1);
  final horizontal = y > 0 ? [y * _k] : const <double>[];
  final vertical = x > 0 ? [x * _k] : const <double>[];
  page = page
      .copyWith(horizontalSpaces: horizontal, verticalSpaces: vertical)
      .withBackgroundSpacing(horizontal, vertical, color, WriteImporter.rulingWidth, dotted: false);

  final margin = ruling.childElements.where((e) => _hasClass(e, 'leftmargin')).firstOrNull;
  final marginX = _number(content.getAttribute('marginLeft')) ?? 0;
  if (margin != null && marginX > 0) {
    final marginColor = _color(parseSvgColor(margin.getAttribute('stroke')) ?? 0xFFFF0000);
    const w = WriteImporter.rulingWidth;
    page = page.copyWith(backgroundStrokes: [
      ...page.backgroundStrokes,
      Stroke(color: marginColor, width: w, kind: StrokeKind.shape, points: [
        PointModel(pos: Offset(marginX * _k, 0), width: w),
        PointModel(pos: Offset(marginX * _k, page.pageHeight), width: w),
      ]),
    ]);
  }
  return page;
}

/// Opacity of an element (`opacity` times `stroke-opacity` or `fill-opacity`).
double _opacity(XmlElement e, String paint) =>
    (_number(e.getAttribute('opacity')) ?? 1) * (_number(e.getAttribute('$paint-opacity')) ?? 1);

Stroke _stroke(List<(Offset, double)> points, int argb, double opacity, {StrokeKind kind = StrokeKind.freehand}) {
  final marker = opacity < 0.99;
  return Stroke(
    color: _color(argb),
    width: -1, // per-point widths
    points: [for (final (p, w) in points) PointModel(pos: p * _k, width: w * _k)],
    kind: kind,
    ink: marker ? StrokeInk.marker : StrokeInk.pen,
  );
}

/// Strokes from a path, null if its form is unknown.
List<Stroke>? _convertPath(XmlElement e, SvgTransform t) {
  final d = e.getAttribute('d');
  if (d == null) return null;
  final List<SvgSubpath> subpaths;
  try {
    subpaths = parseSvgPath(d);
  } on SvgPathException {
    return null;
  } on FormatException {
    return null;
  }
  if (subpaths.isEmpty) return null;

  final fill = parseSvgColor(e.getAttribute('fill'));
  final stroke = parseSvgColor(e.getAttribute('stroke'));
  final fillOpacity = _opacity(e, 'fill'), strokeOpacity = _opacity(e, 'stroke');

  if (_hasClass(e, 'write-flat-pen')) {
    final points = subpaths.length == 1 ? _ladder(subpaths.single, t) : null;
    return points == null ? null : [_stroke(points, fill ?? 0xFF000000, fillOpacity)];
  }
  if (_hasClass(e, 'write-round-pen')) {
    final points = _capsules(subpaths, t);
    return points == null ? null : [_stroke(points, fill ?? 0xFF000000, fillOpacity)];
  }
  if (_hasClass(e, 'write-chisel-pen')) return null;

  // Centrelines: write-stroke-pen, and unclassed paths of older documents drawn with a stroke.
  final isCentreline = _hasClass(e, 'write-stroke-pen') || (stroke != null && fill == null);
  if (isCentreline && stroke != null) {
    final w = (_number(e.getAttribute('stroke-width')) ?? 1) * t.scale;
    return [
      for (final sub in subpaths)
        _stroke([for (final p in sub.flatten()) (t.apply(p), w)], stroke, strokeOpacity,
            kind: sub.hasCurves ? StrokeKind.freehand : StrokeKind.shape),
    ];
  }
  // Unclassed filled paths of older documents: try the flat-pen outline.
  if (fill != null && subpaths.length == 1) {
    final points = _ladder(subpaths.single, t);
    return points == null ? null : [_stroke(points, fill, fillOpacity)];
  }
  return null;
}

/// Centreline and widths of a flat-pen outline: point i and n-1-i are the stroke's two edges at
/// one input point. Null unless the outline is straight segments with an even point count.
List<(Offset, double)>? _ladder(SvgSubpath outline, SvgTransform t) {
  if (outline.hasCurves) return null;
  final v = [for (final p in outline.vertices) t.apply(p)];
  // Dots of the round pen are closed outlines ending on their start point.
  if (v.length.isOdd && v.length > 2 && (v.last - v.first).distance < 0.05) v.removeLast();
  final n = v.length;
  if (n < 2 || n.isOdd) return null;
  return [
    for (var i = 0; i < n ~/ 2; i++) ((v[i] + v[n - 1 - i]) / 2, (v[i] - v[n - 1 - i]).distance),
  ];
}

/// Centreline and widths of a round-pen outline: one capsule per segment (half circle around
/// the start, line along one side, half circle around the end, line back). The lines' ends are
/// the edges at the segment's ends. A capsule without curves (a dot) is read as a ladder.
List<(Offset, double)>? _capsules(List<SvgSubpath> subpaths, SvgTransform t) {
  final points = <(Offset, double)>[];
  for (final sub in subpaths) {
    if (!sub.hasCurves) {
      final ladder = _ladder(sub, t);
      if (ladder == null) return null;
      points.addAll(ladder);
      continue;
    }
    // Ends of the two straight sides: walk the segments, remembering where each line starts.
    final lines = <(Offset, Offset)>[];
    var previous = sub.start;
    for (final s in sub.segments) {
      if (s.controls.isEmpty) lines.add((previous, s.end));
      previous = s.end;
    }
    if (lines.length != 2) return null;
    final startA = t.apply(sub.start), endA = t.apply(lines[0].$1);
    final startB = t.apply(lines[0].$2), endB = t.apply(lines[1].$1);
    final a = ((startA + endA) / 2, (startA - endA).distance);
    final b = ((startB + endB) / 2, (startB - endB).distance);
    if (points.isEmpty || (points.last.$1 - a.$1).distance > a.$2) points.add(a);
    points.add(b);
  }
  return points.isEmpty ? null : points;
}

/// A circle drawn with the shape tool as a closed shape stroke.
Stroke? _convertCircle(XmlElement e, SvgTransform t) {
  final r = _number(e.getAttribute('r'));
  final stroke = parseSvgColor(e.getAttribute('stroke'));
  if (r == null || r <= 0 || stroke == null) return null;
  final cx = _number(e.getAttribute('cx')) ?? 0, cy = _number(e.getAttribute('cy')) ?? 0;
  final w = (_number(e.getAttribute('stroke-width')) ?? 1) * t.scale;
  const steps = 72;
  return _stroke([
    for (var i = 0; i <= steps; i++)
      (t.apply(Offset(cx, cy) + Offset.fromDirection(i / steps * 2 * 3.141592653589793, r)), w),
  ], stroke, _opacity(e, 'stroke'), kind: StrokeKind.shape);
}

/// A picture with its data in the href (`data:image/png;base64,...`). Rotation is not kept.
ImageModel? _convertImage(XmlElement e, SvgTransform t) {
  final href = _attribute(e, 'href');
  if (href == null || e.getAttribute('id') == 'thumbnail') return null;
  final m = RegExp(r'^data:image/(png|jpe?g);base64,', caseSensitive: false).firstMatch(href);
  if (m == null) return null;
  final Uint8List bytes;
  try {
    bytes = base64.decode(href.substring(m.end).replaceAll(RegExp(r'\s'), ''));
  } on FormatException {
    return null;
  }
  final x = _number(e.getAttribute('x')) ?? 0, y = _number(e.getAttribute('y')) ?? 0;
  final w = _number(e.getAttribute('width')), h = _number(e.getAttribute('height'));
  if (w == null || h == null || w <= 0 || h <= 0) return null;
  final topLeft = t.apply(Offset(x, y));
  final sx = Offset(t.a, t.b).distance, sy = Offset(t.c, t.d).distance;
  return ImageModel(
    width: w * sx * _k,
    height: h * sy * _k,
    position: topLeft * _k,
    rotation: 0,
    encodedBytes: bytes,
  );
}
