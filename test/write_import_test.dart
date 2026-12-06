import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frognotes/features/editor/models/page/stroke.dart';
import 'package:frognotes/features/import/formats/write_importer.dart';
import 'package:frognotes/features/import/note_importer.dart';
import 'package:frognotes/features/import/util/svg_path.dart';

/// A 1x1 transparent PNG.
const _png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

const _document = '''
<svg id="write-document" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">
<rect id="write-doc-background" width="100%" height="100%" fill="#808080"/>
<svg class="write-page" x="10" y="0" width="1240px" height="1755px">
  <g class="write-content write-v3" xruling="0" yruling="40" marginLeft="100" papercolor="#FFFFEE" rulecolor="#9F0000FF">
    <g class="ruleline write-std-ruling write-scale-down" fill="none" stroke="#0000FF" stroke-opacity="0.5" stroke-width="1">
      <rect class="pagerect" fill="#FFFFEE" stroke="none" x="0" y="0" width="1240" height="1755" />
      <path class="yrule_1" d="M0 40 l1240 0" />
      <path class="leftmargin" stroke="#FF0000" d="M100 0 l0 1755" />
    </g>
    <path class="write-flat-pen" transform="translate(10,0)" fill="#FF0000" stroke-width="1.6" d="M100 99 l10 0 10 0 0 2 -10 0 -10 0" />
    <path class="write-stroke-pen" fill="none" stroke="#000000" stroke-width="3" stroke-opacity="0.4" stroke-linecap="round" d="M150 300 l150 0" />
    <path class="write-chisel-pen" fill="#000000" d="M0 0 l1 0 0 1" />
    <circle transform="translate(100,100)" fill="none" stroke="#0000FF" stroke-width="2" cx="0" cy="0" r="30" />
    <image transform="matrix(2 0 0 2 -10 -20)" x="5" y="10" width="100" height="50" xlink:href="data:image/png;base64,$_png" />
  </g>
</svg>
<svg class="write-page" x="10" y="1765" width="1240px" height="900px">
  <g class="write-content write-v3" xruling="0" yruling="0" marginLeft="0" papercolor="#FFFFFF" rulecolor="#9F0000FF">
    <path class="write-round-pen" fill="#000000" stroke-width="1.4"
        d="M10 9 c-0.5 0 -1 0.5 -1 1 0 0.5 0.5 1 1 1 l10 0 c0.5 0 1 -0.5 1 -1 0 -0.5 -0.5 -1 -1 -1 l-10 0
           m10 0 c-0.5 0 -1 0.5 -1 1 0 0.5 0.5 1 1 1 l10 0 c0.5 0 1 -0.5 1 -1 0 -0.5 -0.5 -1 -1 -1 l-10 0" />
    <path class="write-round-pen" fill="#000000" d="M50 50 l0.2 0.1 0 -0.01 -0.2 -0.1 0 0.01" />
  </g>
</svg>
<defs id="write-defs">
<image id="thumbnail" xlink:href="data:image/png;base64,$_png"/>
</defs>
</svg>
''';

void main() {
  group('SVG path', () {
    test('absolute and relative commands, implicit line-tos, curves, close', () {
      final subs = parseSvgPath('M10 10 l5 0 0 5 L0 0 h2 v3 c1 1 2 2 3 3 Z m1 1 q1 0 2 2');
      expect(subs, hasLength(2));
      expect(subs[0].vertices, [const Offset(10, 10), const Offset(15, 10), const Offset(15, 15), Offset.zero,
          const Offset(2, 0), const Offset(2, 3), const Offset(5, 6)]);
      expect(subs[0].closed, isTrue);
      expect(subs[1].start, const Offset(11, 11), reason: 'm after Z is relative to the subpath start');
      expect(subs[1].hasCurves, isTrue);
      expect(subs[1].flatten(curveSteps: 2).last, const Offset(13, 13));
    });

    test('numbers without separators', () {
      expect(parseSvgPath('M1-2l.5.5').single.vertices, [const Offset(1, -2), const Offset(1.5, -1.5)]);
    });

    test('transforms compose right to left', () {
      final t = SvgTransform.parse('translate(10,0) scale(2)');
      expect(t.apply(const Offset(1, 1)), const Offset(12, 2));
      expect(t.scale, 2);
      expect(SvgTransform.parse('matrix(1 0 0 1 3 4)').apply(Offset.zero), const Offset(3, 4));
    });

    test('colours', () {
      expect(parseSvgColor('#F00'), 0xFFFF0000);
      expect(parseSvgColor('#123456'), 0xFF123456);
      expect(parseSvgColor('#7F0000FF', eightDigitsAlphaFirst: true), 0x7F0000FF);
      expect(parseSvgColor('none'), isNull);
    });
  });

  group('Write', () {
    const k = WriteImporter.mmPerPx;

    ImportedNote convert({bool gzip = true}) {
      final bytes = utf8.encode(_document);
      return const WriteImporter().convert(gzip ? Uint8List.fromList(GZipEncoder().encode(bytes)) : bytes, title: 'w');
    }

    test('pages, paper and ruling', () {
      final note = convert();
      expect(note.pages, hasLength(2));
      final [first, second] = note.pages;
      expect((first.pageWidth, first.pageHeight), (210, 297), reason: '1240 x 1755 px at 150 dpi, snapped to A4');
      expect(second.pageHeight, closeTo(900 * k, 1e-9));
      expect(first.pageColor.toARGB32(), 0xFFFFFFEE);
      expect(first.horizontalSpaces, [closeTo(40 * k, 1e-9)]);
      expect(first.verticalSpaces, isEmpty);
      final margin = first.backgroundStrokes.last;
      expect(margin.color.toARGB32(), 0xFFFF0000);
      expect(margin.points.first.pos.dx, closeTo(100 * k, 1e-9));
      expect(first.backgroundStrokes.first.color.a, closeTo(0.5, 0.01));
      expect(second.backgroundStrokes, isEmpty);
      expect(note.skipped, {'chisel pen': 1});
    });

    test('plain .svg works too', () {
      expect(convert(gzip: false).pages, hasLength(2));
    });

    test('flat pen outline becomes centreline with widths', () {
      final flat = convert().pages.first.strokes.first;
      expect(flat.color.toARGB32(), 0xFFFF0000);
      expect(flat.ink, StrokeInk.pen);
      // Edges at y 99 and 101, x 100..120, translated by 10.
      expect([for (final p in flat.points) p.pos.dx / k], [closeTo(110, 1e-6), closeTo(120, 1e-6), closeTo(130, 1e-6)]);
      expect([for (final p in flat.points) p.pos.dy / k], everyElement(closeTo(100, 1e-6)));
      expect([for (final p in flat.points) p.width / k], everyElement(closeTo(2, 1e-6)));
    });

    test('stroke pen, transparency as marker, circle', () {
      final [_, line, circle] = convert().pages.first.strokes;
      expect(line.ink, StrokeInk.marker);
      expect(line.color.a, 1);
      expect(line.points.first.width, closeTo(3 * k, 1e-9));
      expect(line.points.last.pos.dx, closeTo(300 * k, 1e-9));
      expect(circle.kind, StrokeKind.shape);
      expect(circle.points.first.pos.dx, closeTo(130 * k, 1e-6));
      expect(circle.color.toARGB32(), 0xFF0000FF);
    });

    test('pictures with their transform; the thumbnail is not a picture', () {
      final images = convert().pages.first.images;
      expect(images, hasLength(1));
      expect(images.single.position.dx, closeTo(0, 1e-9));
      expect(images.single.position.dy, closeTo(0, 1e-9));
      expect(images.single.width, closeTo(200 * k, 1e-9));
      expect(images.single.height, closeTo(100 * k, 1e-9));
    });

    test('round pen capsules and dots', () {
      final [capsules, dot] = convert().pages[1].strokes;
      expect([for (final p in capsules.points) p.pos.dx], [closeTo(10 * k, 1e-6), closeTo(20 * k, 1e-6), closeTo(30 * k, 1e-6)]);
      expect([for (final p in capsules.points) p.pos.dy], everyElement(closeTo(10 * k, 1e-6)));
      expect([for (final p in capsules.points) p.width], everyElement(closeTo(2 * k, 1e-6)));
      expect(dot.points, hasLength(2), reason: 'closed dot outline: 4 points, 2 rungs');
    });

    test('not a Write document', () {
      expect(() => const WriteImporter().convert(utf8.encode('<svg/>'), title: 'x'), throwsA(isA<NoteImportException>()));
      expect(() => const WriteImporter().convert(Uint8List.fromList([1, 2, 3]), title: 'x'), throwsA(isA<NoteImportException>()));
    });

    test('found by extension', () {
      expect(noteImporterFor('/a/b.SVGZ'), isA<WriteImporter>());
      expect(noteImporterFor('/a/b.svg'), isA<WriteImporter>());
    });

    // A real document, not in the repository: WRITE_SAMPLE=/path/to/file.svgz.
    final sample = Platform.environment['WRITE_SAMPLE'];
    test('real document', () {
      final note = const WriteImporter().convert(File(sample!).readAsBytesSync(), title: 'sample');
      final strokes = note.pages.fold<int>(0, (n, page) => n + page.strokes.length);
      final images = note.pages.fold<int>(0, (n, page) => n + page.images.length);
      // ignore: avoid_print
      print('sample: ${note.pages.length} pages, $strokes strokes, $images images, skipped ${note.skipped}');
      expect(note.pages, isNotEmpty);
    }, skip: sample == null ? 'set WRITE_SAMPLE' : null);
  });
}
