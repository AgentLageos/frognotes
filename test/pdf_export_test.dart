import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart' show Offset;
import 'package:flutter_test/flutter_test.dart';
import 'package:frognotes/core/bnf/bnf_repository.dart';
import 'package:frognotes/features/editor/data/document_store.dart';
import 'package:frognotes/features/editor/export/pdf_export.dart';
import 'package:frognotes/features/editor/models/page/image_model.dart';
import 'package:frognotes/features/editor/models/page/page_model.dart';
import 'package:frognotes/features/editor/models/page/point.dart';
import 'package:frognotes/features/editor/models/page/stroke.dart';
import 'package:frognotes/features/editor/models/page/text_box_model.dart';
import 'package:frognotes/features/editor/rendering/pdf_pages.dart';
import 'package:frognotes/features/file_manager/providers/pdf_import_notifier.dart';
import 'package:frognotes/src/rust/api/pdf.dart';
import 'package:frognotes/src/rust/frb_generated.dart';
import 'package:path/path.dart' as p;

/// PDF export with the real pdfium and Rust geometry: a note made from a PDF, with ink, a marker,
/// a picture and a text box on it, exported and read back by pdfium.
///
/// pdfium from `tool/fetch_pdfium.sh`; skipped without it.
void main() {
  final pdfium = p.join(Directory.current.path, 'third_party', 'pdfium', 'linux-x64', 'libpdfium.so');
  final skip = !Platform.isLinux || !File(pdfium).existsSync() ? 'needs tool/fetch_pdfium.sh linux' : null;
  late Directory dir;
  const ptPerMm = 72 / 25.4;

  setUpAll(() async {
    if (skip != null) return;
    await RustLib.init();
    Pdfium.libraryPathOverride = pdfium;
  });

  setUp(() async => dir = await Directory.systemTemp.createTemp('pdf_export_test'));
  tearDown(() async => dir.delete(recursive: true));

  /// RGBA of the pixel at [x], [y] (fractions of the size) of [rgba] with [width] × [height] px.
  List<int> pixel(List<int> rgba, int width, int height, double x, double y) {
    final offset = ((y * height).floor() * width + (x * width).floor()) * 4;
    return rgba.sublist(offset, offset + 4);
  }

  Future<ui.Image> square(ui.Color color) async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawRect(const ui.Rect.fromLTWH(0, 0, 10, 10), ui.Paint()..color = color);
    return recorder.endRecording().toImage(10, 10);
  }

  /// A note from `two_pages.pdf` (A4 portrait with a black square lower left; A4 landscape, red),
  /// with ink on page 1 and a picture and a text box on page 2. Returns its path and page IDs.
  Future<(String, List<int>)> note() async {
    final pdf = p.join(dir.path, 'two_pages.pdf');
    await File(p.join('test', 'fixtures', 'two_pages.pdf')).copy(pdf);
    final path = (await importPdf(pdf))!;
    final store = await DocumentStore.open(path);
    final ids = [for (final id in store.metadata['pageList'] as List) (id as num).toInt()];
    final pages = await store.loadPages(ids);
    // Page 1: a blue line across the middle (solid: a PDF line), a pressure stroke (filled), a
    // yellow marker in the top right.
    final line = Stroke(color: const ui.Color(0xFF0000FF), width: 2, points: [
      for (var x = 20.0; x <= 190; x += 10) PointModel(pos: Offset(x, 148.5), width: 2),
    ]);
    final pressure = Stroke(color: const ui.Color(0xFF00AA00), width: 3, points: [
      for (var i = 0; i <= 10; i++) PointModel(pos: Offset(100, 20.0 + i * 5), width: 1.0 + i * 0.4),
    ]);
    final marker = Stroke(color: const ui.Color(0xFFFFEB3B), width: 8, ink: StrokeInk.marker, points: [
      PointModel(pos: const Offset(150, 30), width: 8),
      PointModel(pos: const Offset(190, 30), width: 8),
    ]);
    // Page 2: a green PNG picture top left, black text bottom right.
    final green = await square(const ui.Color(0xFF00C000));
    final png = (await green.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
    final picture = ImageModel(position: const Offset(10, 10), width: 40, height: 40, rotation: 0, encodedBytes: png);
    final text = TextBoxModel(position: const Offset(200, 150), width: 80, text: 'Hello Hello', fontSize: 10, color: const ui.Color(0xFF000000));
    await store.save([
      pages[0].copyWith(strokes: [line, pressure, marker]),
      pages[1].copyWith(images: [picture], texts: [text]),
    ], () => store.metadata);
    await store.close(ids.toSet());
    return (path, ids);
  }

  test('a note made from a PDF: the PDF pages, ink, marker, picture and text in the export', () async {
    final (path, ids) = await note();
    final out = p.join(dir.path, 'export.pdf');
    final progress = <int>[];
    final repository = await BnfRepository.open(path);
    try {
      await exportNoteToPdf(repository, ids, out, onProgress: (done, total) {
        expect(total, 2);
        progress.add(done);
      }, batch: 1);
    } finally {
      await repository.close();
    }
    expect(progress, [1, 2]);

    final info = await pdfOpen(path: out, offset: 0, length: await File(out).length());
    try {
      expect(info.pageSizes, hasLength(4));
      expect(info.pageSizes[0], closeTo(210 * ptPerMm, 0.5));
      expect(info.pageSizes[1], closeTo(297 * ptPerMm, 0.5));
      expect(info.pageSizes[2], closeTo(297 * ptPerMm, 0.5), reason: 'landscape');

      // Page 1 at 1 px per mm.
      final one = await pdfRender(handle: info.handle, page: 0, pageWidth: 210, pageHeight: 297, x: 0, y: 0, width: 210, height: 297);
      List<int> at1(double xMm, double yMm) => pixel(one, 210, 297, xMm / 210, yMm / 297);
      expect(at1(4, 293), [0, 0, 0, 255], reason: 'the PDF: black square in the lower left');
      expect(at1(105, 148.5), [0, 0, 255, 255], reason: 'blue line');
      expect(at1(100, 60)[1], greaterThan(120), reason: 'green pressure stroke');
      final marker = at1(170, 30);
      expect(marker[0], greaterThan(200), reason: 'yellow marker, see-through on white');
      expect(marker[2], lessThan(200));
      expect(at1(60, 60), [255, 255, 255, 255]);

      // Page 2 (landscape) at 1 px per mm.
      final two = await pdfRender(handle: info.handle, page: 1, pageWidth: 297, pageHeight: 210, x: 0, y: 0, width: 297, height: 210);
      List<int> at2(double xMm, double yMm) => pixel(two, 297, 210, xMm / 297, yMm / 210);
      expect(at2(30, 30)[1], greaterThan(150), reason: 'green picture');
      expect(at2(30, 30)[0], lessThan(60));
      expect(at2(150, 100), [255, 0, 0, 255], reason: 'the red PDF page');
      var dark = 0;
      for (var x = 201.0; x < 260; x += 1) {
        for (var y = 151.0; y < 160; y += 1) {
          if (at2(x, y)[0] < 100) dark++;
        }
      }
      expect(dark, greaterThan(20), reason: 'black text on the red page');
    } finally {
      await pdfClose(handle: info.handle);
    }
  }, skip: skip);

  test('a cancelled export leaves no file', () async {
    final (path, ids) = await note();
    final out = p.join(dir.path, 'cancelled.pdf');
    final repository = await BnfRepository.open(path);
    try {
      var asked = 0;
      await expectLater(exportNoteToPdf(repository, ids, out, cancelled: () => ++asked > 1), throwsA(isA<PdfExportCancelled>()));
    } finally {
      await repository.close();
    }
    expect(File(out).existsSync(), isFalse);
  }, skip: skip);

  test('some pages only', () async {
    final (path, ids) = await note();
    final repository = await BnfRepository.open(path);
    try {
      final out = p.join(dir.path, 'one.pdf');
      await exportNoteToPdf(repository, [ids[1]], out);
      final info = await pdfOpen(path: out, offset: 0, length: await File(out).length());
      expect(info.pageSizes, [closeTo(297 * ptPerMm, 0.5), closeTo(210 * ptPerMm, 0.5)]);
      await pdfClose(handle: info.handle);
    } finally {
      await repository.close();
    }
  }, skip: skip);
  test('the page layout read without decoding matches the decoded page', () async {
    final (path, ids) = await note();
    final repository = await BnfRepository.open(path);
    try {
      final records = await repository.readPages(ids);
      for (final id in ids) {
        final data = records[id]!.data;
        final layout = PageModel.peekLayout(data);
        final page = PageModel.decodeWithoutImages(data).page;
        expect(layout.width, page.pageWidth);
        expect(layout.height, page.pageHeight);
        expect(layout.pdfBackground?.blockID, page.pdfBackground!.blockID);
        expect(layout.pdfBackground?.pageIndex, page.pdfBackground!.pageIndex);
      }
    } finally {
      await repository.close();
    }
  }, skip: skip);
}
