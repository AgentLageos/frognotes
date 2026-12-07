import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frognotes/features/editor/data/document_store.dart';
import 'package:frognotes/features/editor/models/page/stroke.dart';
import 'package:frognotes/features/import/formats/onenote_importer.dart';
import 'package:frognotes/features/import/note_importer.dart';
import 'package:frognotes/src/rust/api/onenote.dart';
import 'package:frognotes/src/rust/frb_generated.dart';
import 'package:path/path.dart' as p;

/// OneNote import. The layout itself is tested in Rust (`cargo test onenote`); here the
/// conversion into pages, and a real section read through the Rust library.
///
/// `test/fixtures/onenote_handwriting.one` is `handwriting_recognition.one` from the test samples
/// of onenote.rs (https://github.com/msiemens/onenote.rs, MPL-2.0): a desktop OneNote page with
/// text, lists, a table, a picture and handwriting. The Rust part needs the release build of the
/// Rust library (`cargo build --release` in `rust/`).
void main() {
  group('convertOnenote', () {
    final note = OnenoteNote(
      pages: [
        OnenotePage(
          title: 'Page',
          width: 210,
          height: 400,
          strokes: [
            OnenoteStroke(points: Float32List.fromList([1, 2, 3, 4]), width: 0.5, color: 0xFFFF0000, marker: false),
            OnenoteStroke(points: Float32List.fromList([5, 6]), width: 6, color: 0xFFFFFF00, marker: true),
            OnenoteStroke(points: Float32List(0), width: 1, color: 0xFF000000, marker: false),
          ],
          images: [OnenoteImage(bytes: Uint8List.fromList([0x89, 0x50, 0x4e, 0x47]), x: 10, y: 20, width: 30, height: 40)],
          texts: [OnenoteText(x: 12.7, y: 6.35, width: 160, text: 'Title\nline', fontSize: 7, color: 0xFF767676)],
        ),
      ],
      skipped: [OnenoteSkipped(kind: 'file', count: 2)],
    );

    test('pages, strokes, pictures and text boxes', () {
      final result = convertOnenote(note, title: 'nb');
      expect(result.title, 'nb');
      expect(result.skipped, {'file': 2});
      final page = result.pages.single;
      expect((page.pageWidth, page.pageHeight), (210, 400));

      expect(page.strokes, hasLength(2), reason: 'stroke without points left out');
      final pen = page.strokes.first;
      expect(pen.points.map((p) => p.pos), [const Offset(1, 2), const Offset(3, 4)]);
      expect(pen.points.map((p) => p.width), [0.5, 0.5]);
      expect(pen.color, const Color(0xFFFF0000));
      expect(pen.ink, StrokeInk.pen);
      expect(page.strokes.last.ink, StrokeInk.marker);

      final image = page.images.single;
      expect((image.position, image.width, image.height), (const Offset(10, 20), 30, 40));

      final text = page.texts.single;
      expect((text.position, text.width, text.text, text.fontSize, text.color),
          (const Offset(12.7, 6.35), 160, 'Title\nline', 7, const Color(0xFF767676)));
    });

    test('no pages', () {
      expect(() => convertOnenote(OnenoteNote(pages: const [], skipped: const []), title: 'x'), throwsA(isA<NoteImportException>()));
    });

    test('found by extension', () {
      expect(noteImporterFor('/a/Notes.ONE'), isA<OnenoteImporter>());
      expect(noteImporterFor('/a/Notebook.onepkg'), isA<OnenoteImporter>());
    });
  });

  group('Rust library', () {
    final library = p.join(Directory.current.path, 'rust', 'target', 'release', 'libfn_renderer.so');
    final skip = !Platform.isLinux || !File(library).existsSync() ? 'needs cargo build --release in rust/' : null;
    setUpAll(() async {
      if (skip == null) await RustLib.init();
    });

    test('importNote of a real section writes a note that opens', () async {
      final dir = await Directory.systemTemp.createTemp('onenote_import_test');
      addTearDown(() => dir.delete(recursive: true));
      final source = p.join(dir.path, 'section.one');
      await File('test/fixtures/onenote_handwriting.one').copy(source);

      final result = await importNote(source);
      expect(p.basename(result.notePath), 'section.bnf');
      expect(result.pageCount, 2);
      expect(result.skipped, isEmpty);

      final store = await DocumentStore.open(result.notePath);
      addTearDown(() => store.close(const {}));
      final ids = [for (final id in store.metadata['pageList'] as List) (id as num).toInt()];
      final pages = await store.loadPages(ids);
      final first = pages.first;
      expect(first.strokes, hasLength(62));
      expect(first.images, hasLength(1));
      expect(first.texts.first.text, 'Test Page');
      expect(first.texts.any((t) => t.text.contains('A | B | C')), isTrue, reason: 'table rows');
      expect(first.texts.any((t) => t.text.contains('HYPERLINK')), isFalse, reason: 'link field codes removed');
      // The handwriting lies on and below the picture, inside the page.
      final image = first.images.single;
      final inkTop = first.strokes.map((s) => s.points.first.pos.dy).reduce((a, b) => a < b ? a : b);
      expect(inkTop, greaterThan(image.position.dy));
      for (final stroke in first.strokes) {
        for (final point in stroke.points) {
          expect(point.pos.dx, inInclusiveRange(0, first.pageWidth));
          expect(point.pos.dy, inInclusiveRange(0, first.pageHeight));
        }
      }
    }, skip: skip);

    test('not a OneNote file', () async {
      final dir = await Directory.systemTemp.createTemp('onenote_import_test');
      addTearDown(() => dir.delete(recursive: true));
      final source = p.join(dir.path, 'bad.one');
      await File(source).writeAsBytes([1, 2, 3, 4]);
      await expectLater(importNote(source), throwsA(isA<NoteImportException>()));
      expect(dir.listSync().map((e) => p.basename(e.path)), ['bad.one'], reason: 'nothing written');
    }, skip: skip);
  });
}
