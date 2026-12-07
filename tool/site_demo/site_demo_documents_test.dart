// Generates the demo notes shown in the screenshots of the project page (site/): handwriting,
// marker, shapes, diagrams, text boxes and an annotated PDF, all made up, nothing personal.
//
// Not part of the normal test run (lives in tool/). Run through tool/site_demo/make.sh, which
// draws the slides PDF first. Environment variables:
//   BN_OUT      output folder (default: build/site_demo)
//   BN_HERSHEY  Hershey script SVG font (default: Inkscape's HersheyScript1.svg). The handwriting
//               is written with this single-stroke font, made irregular so it looks hand-drawn.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frognotes/features/editor/models/page/figure_model.dart';
import 'package:frognotes/features/editor/models/page/page_model.dart';
import 'package:frognotes/features/editor/models/page/point.dart';
import 'package:frognotes/features/editor/models/page/stroke.dart';
import 'package:frognotes/features/editor/models/page/text_box_model.dart';
import 'package:frognotes/features/import/note_importer.dart';

const ink = Color(0xFF15151A);
const blue = Color(0xFF1A3FA0);
const red = Color(0xFFC62828);
const green = Color(0xFF2E7D32);
const yellow = Color(0xFFFFEB3B);
const orange = Color(0xFFFFA726);
const grid = Color(0xFFB0BEC5);

final rnd = Random(7);
double jitter(double a) => (rnd.nextDouble() - 0.5) * 2 * a;

// ------------------------------------------------------------------------------- handwriting

class Glyph {
  Glyph(this.advance, this.paths);
  final double advance;
  final List<List<Offset>> paths; // font units, y up, baseline 0
}

late final Map<String, Glyph> glyphs;

/// Height of a lowercase letter in font units.
const double xHeightUnits = 284;

void loadFont(String path) {
  final svg = File(path).readAsStringSync();
  String? attr(String tag, String name) => RegExp('\\b$name="([^"]*)"').firstMatch(tag)?.group(1);
  String decode(String s) => s
      .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) => String.fromCharCode(int.parse(m[1]!, radix: 16)))
      .replaceAll('&amp;', '&')
      .replaceAll('&apos;', "'")
      .replaceAll('&quot;', '"')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');
  final fallback = double.parse(attr(RegExp(r'<font\b[^>]*>').firstMatch(svg)![0]!, 'horiz-adv-x')!);
  glyphs = {};
  for (final m in RegExp(r'<glyph\b[^>]*>').allMatches(svg)) {
    final tag = m[0]!;
    final unicode = attr(tag, 'unicode');
    if (unicode == null) continue;
    final char = decode(unicode);
    if (char.runes.length != 1) continue;
    final d = attr(tag, 'd') ?? '';
    if (RegExp(r'[A-KN-Za-z]').hasMatch(d)) continue; // only plain M/L polylines are used
    final paths = <List<Offset>>[];
    final tokens = [for (final t in RegExp(r'[ML]|-?\d*\.?\d+').allMatches(d)) t[0]!];
    var command = 'M';
    for (var i = 0; i < tokens.length;) {
      if (tokens[i] == 'M' || tokens[i] == 'L') command = tokens[i++];
      if (i + 1 >= tokens.length) break;
      final p = Offset(double.parse(tokens[i]), double.parse(tokens[i + 1]));
      i += 2;
      if (command == 'M' || paths.isEmpty) paths.add([]);
      paths.last.add(p);
      command = 'L';
    }
    glyphs[char] = Glyph(double.tryParse(attr(tag, 'horiz-adv-x') ?? '') ?? fallback, paths);
  }
}

/// Width of [text] written with x-height [size] (mm).
double textWidth(String text, double size) =>
    text.split('').fold(0.0, (w, c) => w + (c == '²' ? 0.6 * glyphs['2']!.advance : glyphs[c]?.advance ?? 300)) *
    size / xHeightUnits;

/// [text] written by hand with its baseline starting at [at]; x-height [size] mm. Returns the
/// strokes; the right end is at `at.dx + textWidth(text, size)`.
List<Stroke> write(String text, Offset at, {double size = 2.3, Color color = ink, double pen = 0.42, double tilt = 0}) {
  final strokes = <Stroke>[];
  final scale = size / xHeightUnits;
  var x = 0.0, wordStart = 0.0;
  var wordShift = 0.0, wordTurn = 0.0;
  Offset turn(Offset o, double a) => Offset(o.dx * cos(a) - o.dy * sin(a), o.dx * sin(a) + o.dy * cos(a));
  for (var char in text.split('')) {
    if (char == ' ') {
      wordShift = jitter(size * 0.06);
      wordTurn = jitter(0.02);
      wordStart = x + (glyphs[' ']?.advance ?? 300);
    }
    // superscript two: a small 2, raised
    final superscript = char == '²';
    if (superscript) char = '2';
    final glyph = glyphs[char];
    if (glyph == null) {
      x += 300;
      continue;
    }
    final small = superscript ? 0.6 : 1.0;
    final s = scale * small * (1 + jitter(0.04));
    final dy = wordShift + jitter(size * 0.03) - (superscript ? size * 1.1 : 0);
    for (final path in glyph.paths) {
      final points = <PointModel>[];
      for (var i = 0; i < path.length; i++) {
        final local = Offset(x * scale + path[i].dx * s + jitter(0.03), -path[i].dy * s + dy + jitter(0.03));
        // the word is turned slightly about its start, the whole text by [tilt]
        final word = Offset(wordStart * scale, 0);
        final rotated = turn(word + turn(local - word, wordTurn), tilt);
        final t = path.length == 1 ? 0.5 : i / (path.length - 1);
        final pressure = 0.75 + 0.3 * sin(pi * t) + jitter(0.05);
        points.add(PointModel(pos: at + rotated, width: pen * pressure));
      }
      if (points.length == 1) points.add(points.first.copyWith(pos: points.first.pos + const Offset(0.15, 0.1)));
      strokes.add(Stroke(color: color, width: -1, points: points));
    }
    x += glyph.advance * small;
  }
  return strokes;
}

/// Several lines of handwriting, [gap] mm apart, starting with the baseline at [at].
List<Stroke> lines(List<String> texts, Offset at, {double gap = 9, double size = 2.3, Color color = ink}) => [
      for (var i = 0; i < texts.length; i++)
        ...write(texts[i], at + Offset(jitter(0.8), i * gap), size: size, color: color),
    ];

// ----------------------------------------------------------------------------- drawn by hand

/// A pen stroke through [points], resampled and slightly wobbly.
Stroke freehand(List<Offset> points, {Color color = ink, double width = 0.45, StrokeInk inkKind = StrokeInk.pen, double wobble = 0.15}) {
  final out = <PointModel>[];
  final phase = rnd.nextDouble() * 2 * pi, phase2 = rnd.nextDouble() * 2 * pi;
  var travelled = 0.0;
  for (var i = 0; i < points.length; i++) {
    final a = points[i];
    final b = i + 1 < points.length ? points[i + 1] : a;
    final len = (b - a).distance;
    final steps = max(1, (len / 0.6).ceil());
    for (var k = 0; k < (i + 1 < points.length ? steps : 1); k++) {
      final p = Offset.lerp(a, b, k / steps)!;
      final d = travelled + len * k / steps;
      final n = Offset(sin(d * 0.09 + phase), cos(d * 0.07 + phase2)) * wobble;
      out.add(PointModel(pos: p + n, width: width * (0.85 + 0.2 * sin(d * 0.15 + phase))));
    }
    travelled += len;
  }
  return Stroke(color: color, width: -1, points: out, ink: inkKind);
}

/// A clean shape (as from the shape tool or shape recognition).
Stroke shape(List<Offset> points, {Color color = ink, double width = 0.4, StrokeDash? dash}) => Stroke(
      color: color,
      width: -1,
      kind: StrokeKind.shape,
      dash: dash,
      points: [for (final p in points) PointModel(pos: p, width: width)],
    );

/// A loop drawn around [r], overshooting where it closes.
Stroke circleAround(Rect r, {Color color = red, double width = 0.45}) {
  final c = r.center;
  final rx = r.width / 2 + 2.5, ry = r.height / 2 + 2.2;
  final start = rnd.nextDouble() * 2 * pi;
  return freehand([
    for (var k = 0; k <= 60; k++)
      c + Offset(cos(start + k / 52 * 2 * pi) * rx * (1 + k * 0.0015), sin(start + k / 52 * 2 * pi) * ry * (1 - k * 0.001)),
  ], color: color, width: width, wobble: 0.25);
}

/// A hand-drawn arrow from [a] to [b], slightly bent.
List<Stroke> arrow(Offset a, Offset b, {Color color = red, double width = 0.45, double bend = 0.08}) {
  final d = b - a;
  final normal = Offset(-d.dy, d.dx) * bend;
  final shaft = [for (var k = 0; k <= 12; k++) Offset.lerp(a, b, k / 12)! + normal * sin(pi * k / 12)];
  final dir = (b - shaft[10]) / (b - shaft[10]).distance;
  Offset side(double angle) => Offset(dir.dx * cos(angle) - dir.dy * sin(angle), dir.dx * sin(angle) + dir.dy * cos(angle));
  return [
    freehand(shaft, color: color, width: width),
    freehand([b - side(0.45) * 2.8, b, b - side(-0.45) * 2.8], color: color, width: width, wobble: 0.05),
  ];
}

/// Marker over the text box [r] (one or two passes, like a real highlighter).
List<Stroke> highlight(Rect r, {Color color = yellow}) {
  final y = r.center.dy;
  final width = r.height + 1.6;
  return [
    freehand([Offset(r.left - 1, y + jitter(0.3)), Offset(r.right + 1, y + jitter(0.3))],
        color: color, width: width, inkKind: StrokeInk.marker, wobble: 0.2),
  ];
}

/// A wavy underline below [r].
Stroke underline(Rect r, {Color color = red}) => freehand([
      for (var k = 0; k <= 20; k++) Offset(r.left + r.width * k / 20, r.bottom + 1.8 + sin(k * 0.9) * 0.25),
    ], color: color, width: 0.5);

// --------------------------------------------------------------------------------- documents

const a4W = 210.0, a4H = 297.0;

PageModel dottedPage({List<Stroke> strokes = const [], List<TextBoxModel> texts = const [], List<FigureModel> figures = const []}) =>
    PageModel(pageWidth: a4W, pageHeight: a4H, strokes: strokes, texts: texts, figures: figures)
        .withBackgroundSpacing([5], [5], grid, 0.35, dotted: true);

PageModel linedPage({List<Stroke> strokes = const [], List<TextBoxModel> texts = const []}) =>
    PageModel(pageWidth: a4W, pageHeight: a4H, strokes: strokes, texts: texts)
        .withBackgroundSpacing([9], [], grid, 0.15);

TextBoxModel typed(String text, Offset at, double points, {double width = 170, Color color = ink}) =>
    TextBoxModel(position: at, width: width, text: text, fontSize: TextBoxModel.pointsToMm(points), color: color);

ImportedNote signalsAndSystems() {
  // Page 1: Bode plot of the RC low-pass, worked by hand.
  final s = <Stroke>[];
  s.addAll(highlight(Rect.fromLTWH(18, 21, textWidth('Bode plot: RC low-pass', 3.6), 7.5)));
  s.addAll(write('Bode plot: RC low-pass', const Offset(18, 28), size: 3.6, color: blue, pen: 0.5));
  s.addAll(lines([
    'H(s) = 1 / (1 + sRC),     wc = 1 / RC',
    'R = 1.6 kOhm,  C = 100 nF   ->   fc = 1 kHz',
    'at fc:  |H| = -3 dB,  phase = -45°',
  ], const Offset(20, 42)));

  // Bode figure: 10 Hz .. 100 kHz, -60..20 dB, -90..0°.
  const box = Rect.fromLTWH(18, 72, 174, 124);
  const params = {
    'xStartExp': 1, 'xDecades': 4, 'magMin': -60.0, 'magMax': 20.0, 'magStep': 20.0,
    'phaseMin': -90.0, 'phaseMax': 0.0, 'phaseStep': 15.0, 'labels': true,
  };
  final bode = FigureModel(kind: 'bode', position: box.topLeft, width: box.width, height: box.height, params: params);
  // Panel geometry as in BodeFigure.draw (labels on).
  const left = 10.0, top = 1.5, gap = 6.0;
  final panel = (box.height - 4.5 - top - gap) / 2;
  final mag = Rect.fromLTWH(box.left + left, box.top + top, box.width - left - 2, panel);
  final phase = Rect.fromLTWH(mag.left, mag.bottom + gap, mag.width, panel);
  double fx(double f) => mag.left + (log(f) / ln10 - 1) / 4 * mag.width;
  double my(double db) => mag.top + (20 - db) / 80 * mag.height;
  double py(double deg) => phase.top + (0 - deg) / 90 * phase.height;
  const fc = 1000.0;
  final freqs = [for (var k = 0; k <= 80; k++) pow(10, 1 + 4 * k / 80).toDouble()];
  // asymptotes (clean lines), then the real curves by hand
  s.add(shape([Offset(fx(10), my(0)), Offset(fx(fc), my(0)), Offset(fx(1e5), my(-40))],
      color: orange, width: 0.35, dash: const StrokeDash(on: 1.6, off: 1.2, solidFrom: 99)));
  s.add(freehand([for (final f in freqs) Offset(fx(f), my(-10 * log(1 + pow(f / fc, 2)) / ln10))], color: red, width: 0.5, wobble: 0.12));
  s.add(freehand([for (final f in freqs) Offset(fx(f), py(-atan(f / fc) * 180 / pi))], color: blue, width: 0.5, wobble: 0.12));
  final p3 = Offset(fx(fc), my(-3));
  s.add(circleAround(Rect.fromCenter(center: p3, width: 3, height: 3), color: green));
  s.addAll(arrow(p3 + const Offset(16, -16), p3 + const Offset(4, -4), color: green));
  s.addAll(write('-3 dB', p3 + const Offset(18, -17), color: green));
  s.addAll(arrow(Offset(fx(4e3), my(-36)), Offset(fx(9e3), my(-22)), color: red));
  s.addAll(write('-20 dB / decade', Offset(fx(1.1e3), my(-42)), color: red));
  final p45 = Offset(fx(fc), py(-45));
  s.add(circleAround(Rect.fromCenter(center: p45, width: 3, height: 3), color: green));
  s.addAll(write('-45°', p45 + const Offset(5, 7), color: green));

  s.addAll(lines([
    'Check: one decade above fc the gain is down by 20 dB.',
    'High-pass: swap R and C, the slope goes the other way.',
  ], const Offset(20, 214)));
  s.addAll(highlight(Rect.fromLTWH(19, 245.5, textWidth('Lab on Thursday', 2.3), 5), color: const Color(0xFF80DEEA)));
  s.addAll(write('Lab on Thursday', const Offset(20, 250)));
  final after = 20 + textWidth('Lab on Thursday', 2.3);
  s.addAll(arrow(Offset(after + 4, 248), Offset(after + 18, 248), color: ink, bend: 0));
  s.addAll(write('measure the curve', Offset(after + 22, 250)));
  final page1 = dottedPage(strokes: s, figures: [bode]);

  // Page 2: Smith chart page with a matched-load exercise.
  const chartBox = Rect.fromLTWH(5, 5, a4W - 10, a4H - 10);
  final smith = FigureModel(kind: 'smith', position: chartBox.topLeft, width: chartBox.width, height: chartBox.height,
      fixed: true, params: const {'inverted': false, 'labels': true, 'rings': true, 'scales': true});
  // Centre and radius as in SmithChartFigure.draw (rings and scales on).
  const ringWidth = 3.2, scalesHeight = 37.0, scalesGap = 2.5;
  final outer = min(chartBox.width / 2, (chartBox.height - scalesHeight - scalesGap) / 2) - 0.5;
  final radius = outer - 4 * ringWidth;
  final spare = chartBox.height - 2 * (outer + 0.5) - scalesGap - scalesHeight;
  final factor = (1 + spare / scalesHeight).clamp(1.0, 2.0);
  final block = 2 * (outer + 0.5) + scalesGap + scalesHeight * factor;
  final centre = chartBox.topLeft + Offset(chartBox.width / 2, (chartBox.height - block) / 2 + outer + 0.5);
  Offset gamma(double re, double im) => centre + Offset(re, -im) * radius;
  // z = 1 + j: Γ = (1 + 2j) / 5, |Γ| = 0.447, SWR 2.62
  final z = gamma(0.2, 0.4);
  final g = sqrt(0.2);
  final c = <Stroke>[
    shape([for (var k = 0; k <= 120; k++) gamma(g * cos(2 * pi * k / 120), g * sin(2 * pi * k / 120))],
        color: red, width: 0.4, dash: const StrokeDash(on: 2, off: 1.4, solidFrom: 999)),
    freehand([z + const Offset(-1.6, -1.6), z + const Offset(1.6, 1.6)], color: red, width: 0.55, wobble: 0.03),
    freehand([z + const Offset(-1.6, 1.6), z + const Offset(1.6, -1.6)], color: red, width: 0.55, wobble: 0.03),
    shape([centre, z], color: blue, width: 0.35),
    ...write('z = 1 + j', z + const Offset(3, -3), color: red, size: 2.6),
    ...write('SWR = 2.6', gamma(-0.42, -0.56), color: red, size: 2.6),
  ];
  c.addAll(arrow(gamma(-0.12, -0.5), gamma(-0.2, -0.38), color: red, bend: 0.1));
  final from = atan2(0.4, 0.2);
  c.addAll(arrow(gamma(0.62 * cos(from), 0.62 * sin(from)), gamma(0.62 * cos(from - 0.8), 0.62 * sin(from - 0.8)),
      color: blue, bend: -0.12));
  c.addAll(write('toward generator', gamma(0.05, 0.74), color: blue, size: 2.4));
  final page2 = PageModel(pageWidth: a4W, pageHeight: a4H, strokes: c, figures: [smith]);
  return ImportedNote(title: 'Signals and Systems', pages: [page1, page2]);
}

ImportedNote lecture(String slidesBase) {
  final meta = jsonDecode(File('$slidesBase.json').readAsStringSync()) as Map<String, dynamic>;
  final w = (meta['width'] as num).toDouble(), h = (meta['height'] as num).toDouble();
  final boxes = (meta['boxes'] as Map<String, dynamic>).map((k, v) {
    final b = v as Map<String, dynamic>;
    return MapEntry(k, (b['page'] as int, Rect.fromLTWH((b['x'] as num).toDouble(), (b['y'] as num).toDouble(),
        (b['w'] as num).toDouble(), (b['h'] as num).toDouble())));
  });
  Rect r(String name) => boxes[name]!.$2;
  final ink = List.generate(meta['pages'] as int, (_) => <Stroke>[]);

  ink[0].add(underline(r('title'), color: yellow));
  ink[0].addAll(write('exam topic!', r('title').topRight + const Offset(12, 6), color: yellow, size: 3.4, pen: 0.55, tilt: -0.12));

  ink[1].addAll(highlight(r('divider')));
  ink[1].add(circleAround(r('capacitor').inflate(1), color: blue));
  ink[1].addAll(arrow(r('capacitor').centerRight + const Offset(5, 4), r('capacitor').centerRight + const Offset(32, 22), color: blue));
  ink[1].addAll(lines(['high f: C is a short,', 'so u_out -> 0'], r('capacitor').centerRight + const Offset(36, 28), gap: 7, color: blue, size: 2.4));
  ink[1].addAll(write('low f: C is open, u_out = u_in', r('zc').bottomLeft + const Offset(85, -1), color: blue, size: 2.4));

  ink[2].addAll(highlight(r('h').inflate(1)));
  ink[2].add(circleAround(r('fc'), color: red));
  ink[2].addAll(write('remember!', r('fc').topRight + const Offset(10, 3), color: red, size: 3));
  ink[2].addAll(highlight(r('slope'), color: const Color(0xFFA5D6A7)));
  ink[2].addAll(arrow(r('slope').centerRight + const Offset(28, 0), r('slope').centerRight + const Offset(4, 0), color: green, bend: 0.03));
  ink[2].addAll(write('one pole', r('slope').centerRight + const Offset(31, 1.5), color: green, size: 2.6));

  const fcAnswer = '= 1 / (2 pi RC) = 995 Hz';
  ink[3].addAll(write(fcAnswer, r('q_fc').bottomRight + const Offset(6, 0), color: blue, size: 2.6));
  final hz = textWidth('995 Hz', 2.6);
  ink[3].add(underline(Rect.fromLTWH(r('q_fc').right + 6 + textWidth(fcAnswer, 2.6) - hz, r('q_fc').top, hz, r('q_fc').height),
      color: red));
  ink[3].addAll(write('one decade above fc', r('q_att').bottomRight + const Offset(6, 0), color: blue, size: 2.6));
  final work = r('q_att').bottomLeft + const Offset(10, 22);
  ink[3].addAll(lines(['|H(10 kHz)| = 1 / sqrt(1 + 100) = 0.1', '-> -20 dB'], work, gap: 10, color: blue, size: 2.6));
  ink[3].add(circleAround(Rect.fromLTWH(work.dx, work.dy + 10 - 4.5, textWidth('-> -20 dB', 2.6), 5), color: red));

  const blockID = 1;
  final pages = [
    for (var i = 0; i < ink.length; i++)
      PageModel(pageWidth: w, pageHeight: h, strokes: ink[i], pdfBackground: PdfBackground(blockID: blockID, pageIndex: i)),
  ];
  return ImportedNote(title: 'Lecture 4 - RC filters', pages: pages,
      pdfs: {blockID: Uint8List.fromList(File('$slidesBase.pdf').readAsBytesSync())});
}

ImportedNote pendulumLab() {
  final s = <Stroke>[];
  // pencil sketch of the pendulum
  const pivot = Offset(150, 196);
  final bob = pivot + Offset(sin(0.35), cos(0.35)) * 48;
  s.add(freehand([pivot - const Offset(18, 0), pivot + const Offset(20, 0)], inkKind: StrokeInk.pencil, width: 0.6));
  for (var k = 0; k < 7; k++) {
    s.add(freehand([pivot + Offset(-16 + k * 5.5, 0), pivot + Offset(-20 + k * 5.5, -4.5)],
        inkKind: StrokeInk.pencil, width: 0.4, wobble: 0.03));
  }
  s.add(freehand([pivot, bob], inkKind: StrokeInk.pencil, width: 0.45));
  s.add(freehand([pivot, pivot + const Offset(0, 52)], inkKind: StrokeInk.pencil, width: 0.3,
      wobble: 0.05)); // rest position
  s.add(freehand([for (var k = 0; k <= 40; k++) bob + Offset(cos(2 * pi * k / 36), sin(2 * pi * k / 36)) * 4.5],
      inkKind: StrokeInk.pencil, width: 0.5, wobble: 0.1));
  s.add(freehand([for (var k = 0; k <= 10; k++) pivot + Offset(sin(0.35 * k / 10), cos(0.35 * k / 10)) * 16],
      inkKind: StrokeInk.pencil, width: 0.35, wobble: 0.03));
  s.addAll(write('phi', pivot + const Offset(2, 22), size: 2));
  s.addAll(write('l', pivot + const Offset(13, 26), size: 2.4));
  s.addAll(write('m', bob + const Offset(6, 2), size: 2.4));

  s.addAll(lines([
    'Small angles:  T = 2 pi sqrt( l / g )',
    'Measure 10 periods, then divide by 10.',
    'Length l from pivot to the centre of the bob.',
  ], const Offset(20, 60), gap: 9));
  s.addAll(highlight(Rect.fromLTWH(20 + textWidth('Small angles:  ', 2.3), 55.5, textWidth('T = 2 pi sqrt( l / g )', 2.3), 5)));

  // table
  const top = 112.0, rowH = 9.0, cols = [20.0, 60.0, 100.0, 140.0, 185.0];
  const rows = [
    ['l / m', '10 T / s', 'T / s', 'g / m/s²'],
    ['0.40', '12.7', '1.27', '9.79'],
    ['0.60', '15.5', '1.55', '9.86'],
    ['0.80', '17.9', '1.79', '9.86'],
    ['1.00', '20.1', '2.01', '9.77'],
  ];
  for (var i = 0; i <= rows.length; i++) {
    s.add(shape([Offset(cols.first, top + i * rowH), Offset(cols.last, top + i * rowH)], width: i == 1 ? 0.45 : 0.25));
  }
  for (final x in cols) {
    s.add(shape([Offset(x, top), Offset(x, top + rows.length * rowH)], width: 0.25));
  }
  for (var i = 0; i < rows.length; i++) {
    for (var j = 0; j < 4; j++) {
      s.addAll(write(rows[i][j], Offset(cols[j] + 4, top + i * rowH + 6.5), color: i == 0 ? blue : ink, size: 2.2));
    }
  }
  s.addAll(write('mean:  g = 9.82 m/s²', const Offset(22, 172), size: 2.6, color: red));
  s.add(circleAround(Rect.fromLTWH(22, 167, textWidth('mean:  g = 9.82 m/s²', 2.6), 6), color: red));
  s.addAll(lines([
    'Error mostly from the stopwatch:',
    'about 0.2 s on 10 periods.',
    'Next time: use a light gate.',
  ], const Offset(20, 205)));

  final page = linedPage(strokes: s, texts: [
    typed('Lab 2: Pendulum', const Offset(20, 22), 22, color: blue),
    typed('Goal: measure g with a simple pendulum at four lengths.', const Offset(20, 36), 11),
  ]);
  return ImportedNote(title: 'Pendulum lab', pages: [page]);
}

ImportedNote weekendTrip() {
  final s = <Stroke>[];
  s.addAll(write('Weekend trip', const Offset(20, 30), size: 4.2, color: green, pen: 0.55));
  s.add(underline(Rect.fromLTWH(20, 24, textWidth('Weekend trip', 4.2), 6), color: green));
  const items = ['tent and sleeping bags', 'train tickets', 'map + compass', 'food for two days', 'rain jackets', 'camera'];
  const done = [true, true, false, true, false, false];
  for (var i = 0; i < items.length; i++) {
    final y = 50.0 + i * 10;
    s.add(shape([Offset(22, y - 4), Offset(26, y - 4), Offset(26, y), Offset(22, y), Offset(22, y - 4)], width: 0.35));
    if (done[i]) {
      s.add(freehand([Offset(22.3, y - 2.4), Offset(23.8, y - 0.4), Offset(27.5, y - 6)], color: green, width: 0.55, wobble: 0.03));
    }
    s.addAll(write(items[i], Offset(30, y)));
  }
  s.addAll(highlight(Rect.fromLTWH(29.5, 66, textWidth('map + compass', 2.3), 5), color: orange));

  // map sketch: lake, river, dotted route
  const map = Rect.fromLTWH(105, 44, 88, 70);
  s.add(shape([map.topLeft, map.topRight, map.bottomRight, map.bottomLeft, map.topLeft], width: 0.3));
  s.add(freehand([for (var k = 0; k <= 50; k++) const Offset(170, 64) + Offset(cos(2 * pi * k / 46) * 12, sin(2 * pi * k / 46) * 7)],
      color: blue, width: 0.45));
  s.add(freehand([const Offset(158, 66), const Offset(145, 74), const Offset(138, 90), const Offset(124, 98), const Offset(106, 102)],
      color: blue, width: 0.45));
  s.add(shape([const Offset(112, 56), const Offset(128, 60), const Offset(140, 58), const Offset(150, 64), const Offset(156, 76),
      const Offset(168, 84), const Offset(182, 100)], color: red, width: 0.6, dash: const StrokeDash(on: 0, off: 1.6, solidFrom: 99)));
  s.add(freehand([for (var k = 0; k <= 40; k++) const Offset(112, 56) + Offset(cos(2 * pi * k / 36), sin(2 * pi * k / 36)) * 1.6],
      color: red, width: 0.6));
  s.add(shape([const Offset(178, 100), const Offset(182, 93), const Offset(186, 100), const Offset(178, 100)], color: green, width: 0.5));
  s.addAll(write('station', const Offset(108, 52), size: 2, color: red));
  s.addAll(write('lake', const Offset(165, 66), size: 2, color: blue));
  s.addAll(write('camp', const Offset(170, 108), size: 2, color: green));
  s.addAll(write('12 km', const Offset(150, 92), size: 2, color: red, tilt: 0.5));

  s.addAll(lines([
    'Saturday: train at 8:15, walk along the river.',
    'Sunday: back before dark, last train 18:40.',
  ], const Offset(20, 135)));
  return ImportedNote(title: 'Weekend trip', pages: [dottedPage(strokes: s)]);
}

void main() {
  test('generate the demo notes for the project page', () async {
    final env = Platform.environment;
    final out = env['BN_OUT'] ?? 'build/site_demo';
    loadFont(env['BN_HERSHEY'] ?? '/usr/share/inkscape/extensions/svg_fonts/HersheyScript1.svg');
    Directory(out).createSync(recursive: true);
    final notes = [signalsAndSystems(), lecture('$out/rc_filters'), pendulumLab(), weekendTrip()];
    for (final note in notes) {
      final path = '$out/${note.title}.bnf';
      if (File(path).existsSync()) File(path).deleteSync();
      await writeImportedNote(note, path);
      final strokes = note.pages.fold<int>(0, (a, p) => a + p.strokes.length);
      print('wrote $path: ${note.pages.length} pages, $strokes strokes, ${File(path).lengthSync()} bytes');
    }
  });
}
