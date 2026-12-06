import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frognotes/features/editor/data/document_store.dart';
import 'package:frognotes/features/editor/models/page/stroke.dart';
import 'package:frognotes/features/import/formats/goodnotes_importer.dart';
import 'package:frognotes/features/import/note_importer.dart';
import 'package:frognotes/features/import/util/lz4.dart';
import 'package:frognotes/features/import/util/protobuf_reader.dart';
import 'package:path/path.dart' as p;

/// Minimal protobuf writer for building test files.
class _Pb {
  final _b = BytesBuilder();

  static List<int> _varint(int v) {
    final out = <int>[];
    while (v >= 0x80) {
      out.add((v & 0x7f) | 0x80);
      v >>= 7;
    }
    out.add(v);
    return out;
  }

  _Pb int_(int field, int v) => this.._b.add([..._varint(field << 3), ..._varint(v)]);

  _Pb bytes(int field, List<int> v) => this.._b.add([..._varint(field << 3 | 2), ..._varint(v.length), ...v]);

  _Pb str(int field, String v) => bytes(field, utf8.encode(v));

  _Pb msg(int field, _Pb m) => bytes(field, m.build());

  _Pb f32(int field, double v) =>
      this.._b.add([..._varint(field << 3 | 5), ...(ByteData(4)..setFloat32(0, v, Endian.little)).buffer.asUint8List()]);

  Uint8List build() => _b.toBytes();
}

/// Length-delimited records.
Uint8List _records(List<_Pb> records) {
  final b = BytesBuilder();
  for (final r in records) {
    final bytes = r.build();
    b.add(_Pb._varint(bytes.length));
    b.add(bytes);
  }
  return b.toBytes();
}

_Pb _register(String value, int version) => _Pb().str(1, value).msg(2, _Pb().int_(1, version));

/// A tpl blob with signature [sig] and packed [values], in a stored (uncompressed) Apple LZ4 frame.
Uint8List _tplBlob(String sig, List<int> values) {
  final body = [...ascii.encode(sig), 0, ...values];
  final raw = [...ascii.encode('tpl'), 0, ...(ByteData(4)..setUint32(0, 8 + body.length, Endian.little)).buffer.asUint8List(), ...body];
  return Uint8List.fromList([
    ...ascii.encode('bv4-'),
    ...(ByteData(4)..setUint32(0, raw.length, Endian.little)).buffer.asUint8List(),
    ...raw,
    ...ascii.encode(r'bv4$'),
  ]);
}

List<int> _u16(int v) => (ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List();
List<int> _u32(int v) => (ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List();
List<int> _f32s(List<double> v) => [for (final x in v) ...(ByteData(4)..setFloat32(0, x, Endian.little)).buffer.asUint8List()];

void main() {
  group('lz4', () {
    test('raw block with literals and an overlapping match', () {
      // "abc", then a match of 6 at offset 3 -> "abcabcabc"
      final block = Uint8List.fromList([0x32, ...ascii.encode('abc'), 3, 0]);
      expect(ascii.decode(lz4DecompressBlock(block, 9)), 'abcabcabc');
    });

    test('Apple framing: compressed and stored blocks, end marker', () {
      final compressed = [0x32, ...ascii.encode('abc'), 3, 0];
      final data = Uint8List.fromList([
        ...ascii.encode('bv41'), ..._u32(9), ..._u32(compressed.length), ...compressed,
        ...ascii.encode('bv4-'), ..._u32(2), ...ascii.encode('de'),
        ...ascii.encode(r'bv4$'),
      ]);
      expect(isAppleLz4(data), isTrue);
      expect(ascii.decode(appleLz4Decompress(data)), 'abcabcabcde');
    });

    test('invalid offsets are rejected', () {
      expect(() => lz4DecompressBlock(Uint8List.fromList([0x10, 0x61, 5, 0]), 5), throwsA(isA<Lz4FormatException>()));
    });
  });

  test('protobuf reader: varints, floats, nested and repeated messages', () {
    final data = _Pb().int_(1, 300).f32(2, 1.5).msg(3, _Pb().str(1, 'a')).msg(3, _Pb().str(1, 'b')).build();
    final m = ProtoMessage.decode(data);
    expect(m.integer(1), 300);
    expect(m.float32(2), 1.5);
    expect(m.bytes(2), isNull, reason: 'a fixed32 is not length-delimited');
    expect([for (final s in m.messages(3)) s.string(1)], ['a', 'b']);
    expect(m.message(3)!.string(1), 'b', reason: 'last one wins');
    expect(() => ProtoMessage.decode(Uint8List.fromList([0x0a, 5, 1])), throwsA(isA<ProtobufFormatException>()));
  });

  group('GoodNotes', () {
    // Two pages on a 2-page PDF; created in one order, sorted by position key; a third deleted.
    const pageA = 'AAAAAAAA-0000-0000-0000-00000000000A';
    const pageB = 'BBBBBBBB-0000-0000-0000-00000000000B';
    const pageC = 'CCCCCCCC-0000-0000-0000-00000000000C';
    // The notes index names pages with another last character than the event log.
    String indexID(String id) => '${id.substring(0, 35)}F';

    Uint8List notebook() {
      final pdf = ascii.encode('%PDF-1.4 fake');
      final events = _records([
        _Pb().str(1, 'L1').msg(2, _Pb().str(4, 'PAPER').int_(5, 1).msg(8, _Pb().f32(1, 1320).f32(2, 990))),
        _Pb().str(1, 'L2').msg(2, _Pb().str(4, 'PAPER').int_(5, 2).msg(8, _Pb().f32(1, 1320).f32(2, 990))),
        _Pb().str(1, pageA).msg(54, _Pb().str(2, pageA).msg(3, _register('L1', 1)).msg(4, _register('b', 1))),
        _Pb().str(1, pageB).msg(54, _Pb().str(2, pageB).msg(3, _register('L1', 1)).msg(4, _register('a', 1))),
        _Pb().str(1, pageC).msg(54, _Pb().str(2, pageC).msg(3, _register('L1', 1)).msg(4, _register('c', 1))),
        _Pb().str(1, pageB).msg(3, _Pb().str(2, pageB).msg(3, _register('L2', 2))), // B gets PDF page 2
        _Pb().str(1, 'DOC').msg(56, _Pb().str(1, 'DOC').str(2, pageC)),
        _Pb().str(1, 'PAPER').msg(6, _Pb().str(1, 'PAPER').str(2, 'FILE')),
      ]);
      final notesIndex = _records([
        for (final id in [pageA, pageB, pageC]) _Pb().str(1, indexID(id)).str(2, 'notes/${indexID(id)}'),
      ]);
      // Page B: a pressure stroke (move + one segment), a deleted stroke, a highlighter in the
      // uniform layout, a two-point line shape moved by (10, 0), and a text box.
      final pressure = _tplBlob('vA(v)A(u)A(u)', [
        ..._u16(2),
        ..._u32(2), ..._u16(0), ..._u16(1),
        ..._u32(3), ..._f32s([110, 220, 0.5]),
        ..._u32(6), ..._f32s([112, 220, 0.5, 114, 220, 1.0]),
      ]);
      final uniform = _tplBlob('vuA(v)A(S(uu))A(S(uuuu))vA(f)', [
        ..._u16(2), ..._f32s([12]),
        ..._u32(2), ..._u16(0), ..._u16(1),
        ..._u32(1), ..._f32s([0, 0]),
        ..._u32(1), ..._f32s([50, 0, 100, 0]),
        ..._u16(1), ..._u32(0),
      ]);
      final emptyStyle = _tplBlob('vuA(v)A(S(uu))A(S(uuuu))vA(f)', [..._u16(2), ..._f32s([2]), ..._u32(0), ..._u32(0), ..._u32(0), ..._u16(1), ..._u32(0)]);
      _Pb header(String id, {bool deleted = false}) => _Pb().str(1, id).int_(16, 24).int_(3, deleted ? 1 : 0);
      final pageBNotes = _records([
        header('S1'), _Pb().msg(7, _Pb().str(1, 'S1').bytes(2, pressure).msg(4, _Pb().f32(1, 1).f32(4, 1))),
        header('S2', deleted: true), _Pb().msg(7, _Pb().str(1, 'S2').bytes(2, pressure)),
        header('H1'), _Pb().msg(7, _Pb().str(1, 'H1').bytes(2, uniform).msg(4, _Pb().f32(2, 1).f32(4, 0.5))),
        header('L1'), _Pb().msg(7, _Pb().str(1, 'L1').bytes(2, emptyStyle).msg(6, _Pb().f32(1, 10).f32(2, 0))
            .msg(9, _Pb().msg(1, _Pb().msg(1, _Pb().f32(1, 0).f32(2, 0)).msg(1, _Pb().f32(1, 100).f32(2, 0))).f32(15, 2))),
        header('T1'), _Pb().msg(8, _Pb().str(1, 'T1')),
      ]);
      final archive = Archive()
        ..add(ArchiveFile.bytes('index.events.pb', events))
        ..add(ArchiveFile.bytes('index.notes.pb', notesIndex))
        ..add(ArchiveFile.bytes('notes/${indexID(pageA)}', Uint8List(0)))
        ..add(ArchiveFile.bytes('notes/${indexID(pageB)}', pageBNotes))
        ..add(ArchiveFile.bytes('notes/${indexID(pageC)}', Uint8List(0)))
        ..add(ArchiveFile.bytes('attachments/FILE', pdf));
      return Uint8List.fromList(ZipEncoder().encode(archive));
    }

    test('pages, order, backgrounds, ink and skipped elements', () {
      const k = GoodnotesImporter.mmPerUnit;
      final note = const GoodnotesImporter().convert(notebook(), title: 'nb');
      expect(note.pages, hasLength(2), reason: 'page C is deleted');
      final [first, second] = note.pages;
      expect(first.strokes, isNotEmpty, reason: 'page B (key "a") comes before page A (key "b")');
      expect(second.strokes, isEmpty);
      expect(first.pageWidth, closeTo(1320 * k, 1e-6));
      expect(first.pageHeight, closeTo(990 * k, 1e-6));
      expect(note.pdfs, hasLength(1));
      expect(first.pdfBackground!.pageIndex, 1, reason: 'B was moved to layer L2 = PDF page 2');
      expect(second.pdfBackground!.pageIndex, 0);
      expect(first.pdfBackground!.blockID, second.pdfBackground!.blockID, reason: 'one PDF block per attachment');
      expect(note.skipped, {'text': 1});

      expect(first.strokes, hasLength(3), reason: 'the deleted stroke is left out');
      final [pen, marker, line] = first.strokes;
      expect(pen.ink, StrokeInk.pen);
      expect(pen.color.r, 1);
      expect(pen.points.first.pos.dx, closeTo(110 * k, 1e-6));
      expect(pen.points.first.width, closeTo(1.0 * k, 1e-6), reason: 'width is twice the stored radius');
      expect(pen.points.last.pos.dx, closeTo(114 * k, 1e-6));
      expect(pen.points.last.width, closeTo(2.0 * k, 1e-6));

      expect(marker.ink, StrokeInk.marker, reason: 'alpha below 1');
      expect(marker.color.a, 1, reason: 'markers are stored solid');
      expect(marker.points.first.width, closeTo(12 * 11 / 12 * k, 1e-6));
      expect(marker.points.last.pos.dx, closeTo(100 * k, 1e-6));

      expect(line.kind, StrokeKind.shape);
      expect(line.points.map((p) => p.pos.dx / k), [closeTo(10, 1e-4), closeTo(110, 1e-4)], reason: 'translated by 10');
    });

    test('not a GoodNotes file', () {
      expect(() => const GoodnotesImporter().convert(Uint8List.fromList([1, 2, 3]), title: 'x'), throwsA(isA<NoteImportException>()));
    });

    test('importNote writes a note that opens', () async {
      final dir = await Directory.systemTemp.createTemp('goodnotes_import_test');
      addTearDown(() => dir.delete(recursive: true));
      final source = p.join(dir.path, 'nb.goodnotes');
      await File(source).writeAsBytes(notebook());
      final result = await importNote(source);
      expect(p.basename(result.notePath), 'nb.bnf');
      expect(dir.listSync().map((e) => p.basename(e.path)).toSet(), {'nb.goodnotes', 'nb.bnf'}, reason: 'no temp files left');

      final store = await DocumentStore.open(result.notePath);
      addTearDown(() => store.close(const {}));
      final ids = [for (final id in store.metadata['pageList'] as List) (id as num).toInt()];
      final pages = await store.loadPages(ids);
      expect(pages, hasLength(2));
      expect(pages.first.strokes, hasLength(3));
      expect(pages.first.pdfBackground, isNotNull);
      expect(store.repository.pdfIDs, {pages.first.pdfBackground!.blockID});
    });

    // A real notebook, not in the repository: GOODNOTES_SAMPLE=/path/to/file.goodnotes.
    final sample = Platform.environment['GOODNOTES_SAMPLE'];
    test('real notebook', () {
      final note = const GoodnotesImporter().convert(File(sample!).readAsBytesSync(), title: 'sample');
      final strokes = note.pages.fold<int>(0, (n, page) => n + page.strokes.length);
      // ignore: avoid_print
      print('sample: ${note.pages.length} pages, $strokes strokes, ${note.pdfs.length} PDFs, skipped ${note.skipped}, '
          'pages ${[for (final page in note.pages) '${page.pageWidth.toStringAsFixed(1)}x${page.pageHeight.toStringAsFixed(1)}'
              ' pdf ${page.pdfBackground?.pageIndex} ${page.strokes.length} strokes']}');
      expect(note.pages, isNotEmpty);
    }, skip: sample == null ? 'set GOODNOTES_SAMPLE' : null);
  });
}
