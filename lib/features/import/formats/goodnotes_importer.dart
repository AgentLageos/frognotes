import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/painting.dart' show Color, Offset;

import '../../../core/utils/id_generator.dart';
import '../../editor/models/page/image_model.dart';
import '../../editor/models/page/page_model.dart';
import '../../editor/models/page/point.dart';
import '../../editor/models/page/stroke.dart';
import '../note_importer.dart';
import '../util/lz4.dart';
import '../util/protobuf_reader.dart';

/// GoodNotes 5 / 6 notebooks (`.goodnotes`).
///
/// The format is undocumented; this follows what has been reverse-engineered and was checked
/// against real files. A `.goodnotes` file is a ZIP archive:
///
/// - `index.events.pb`: the document's operation log (length-delimited protobuf records, see
///   [_EventLog]): pages, their order, their paper ("layer": a PDF page or picture and the canvas
///   size) and deletions.
/// - `index.notes.pb` / `index.attachments.pb`: IDs to archive paths of page and attachment files.
/// - `notes/<page id>`: a page's elements as pairs of records, a header and a body ([_readPage]).
///   Ink geometry is in a compressed "tpl" blob ([_Tpl]).
/// - `attachments/<id>`: PDFs (paper, also built-in paper like ruled pages) and pictures.
/// - `search/`, `thumbnail.jpg`, `schema.pb`: not needed.
///
/// Converted: pen, highlighter and pencil ink, straight lines and polylines drawn with the shape
/// tool, pictures, paper PDFs as PDF backgrounds. Left out (counted in [ImportedNote.skipped]):
/// text, other shapes (rectangles, ellipses, curves), shape fills, connectors and anything with
/// an unknown layout.
class GoodnotesImporter extends NoteFormatImporter {
  const GoodnotesImporter();

  @override
  String get formatName => 'GoodNotes';

  @override
  List<String> get extensions => const ['.goodnotes'];

  /// Millimetres per canvas unit. GoodNotes canvases map to their paper at 6/11 pt per unit (an
  /// A4 page is 1091.35 x 1543.47 units); a point is 25.4/72 mm.
  static const double mmPerUnit = 6 / 11 * 25.4 / 72;

  /// Canvas size of pages whose paper doesn't give one: A4.
  static const double a4Width = 1091.3467, a4Height = 1543.4650;

  /// Full width of uniform-width ink per stored width unit.
  static const double uniformWidthFactor = 11 / 12;

  @override
  ImportedNote convert(Uint8List bytes, {required String title}) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (e) {
      throw NoteImportException('Not a GoodNotes file (no ZIP archive): $e');
    }
    final files = <String, ArchiveFile>{
      for (final file in archive.files)
        if (file.isFile) file.name: file,
    };
    Uint8List? read(String name) => files[name]?.readBytes();

    final notesIndex = read('index.notes.pb');
    if (notesIndex == null) throw NoteImportException('Not a GoodNotes file (no index.notes.pb)');

    final skipped = <String, int>{};
    void skip(String kind) => skipped[kind] = (skipped[kind] ?? 0) + 1;

    // Page ID -> notes file, in index order.
    final pageFiles = <String, String>{};
    for (final record in _records(notesIndex)) {
      final id = record.string(1), path = record.string(2);
      if (id != null && path != null) pageFiles[_pageKey(id)] = path;
    }

    // Attachment ID -> archive path.
    final attachmentPaths = <String, String>{};
    for (final record in _records(read('index.attachments.pb'))) {
      final id = record.string(1), path = record.string(2);
      if (id != null && path != null) attachmentPaths[id] = path;
    }
    final events = _EventLog.parse(read('index.events.pb'));
    for (final entry in events.attachmentFiles.entries) {
      attachmentPaths.putIfAbsent(entry.key, () => 'attachments/${entry.value}');
    }
    Uint8List? attachment(String id) => read(attachmentPaths[id] ?? 'attachments/$id');

    // Pages in document order: the event log's pages that still exist (sorted by position key),
    // then pages only the index knows.
    final order = <String>[
      for (final page in events.orderedPages)
        if (pageFiles.containsKey(page)) page,
    ];
    for (final page in pageFiles.keys) {
      if (!order.contains(page) && !events.deletedPages.contains(page)) order.add(page);
    }

    final pdfs = <int, Uint8List>{};
    final pdfBlocks = <String, int>{}; // paper attachment ID -> PDF block ID
    final pages = <PageModel>[];
    for (final pageKey in order) {
      final layer = events.layers[events.pageLayers[pageKey]];
      final canvasWidth = layer?.canvasWidth ?? a4Width;
      final canvasHeight = layer?.canvasHeight ?? a4Height;
      final width = canvasWidth * mmPerUnit, height = canvasHeight * mmPerUnit;

      PdfBackground? pdfBackground;
      ImageModel? backgroundImage;
      final paperID = layer?.paperID;
      final paper = paperID == null ? null : attachment(paperID);
      if (paper != null && _isPdf(paper)) {
        final blockID = pdfBlocks[paperID!] ??= IdGenerator.next();
        pdfs[blockID] = paper;
        pdfBackground = PdfBackground(blockID: blockID, pageIndex: math.max(0, (layer!.paperPage ?? 1) - 1));
      } else if (paper != null && _isPicture(paper)) {
        backgroundImage = ImageModel(width: width, height: height, position: Offset.zero, rotation: 0, encodedBytes: paper);
      } else if (paperID != null) {
        skip('paper');
      }

      final content = _readPage(read(pageFiles[pageKey]!) ?? Uint8List(0), attachment, skip);
      pages.add(PageModel(
        pageWidth: width,
        pageHeight: height,
        strokes: content.strokes,
        images: content.images,
        pdfBackground: pdfBackground,
        backgroundImage: backgroundImage,
      ));
    }
    if (pages.isEmpty) throw NoteImportException('The GoodNotes file has no pages');
    return ImportedNote(title: title, pages: pages, pdfs: pdfs, skipped: skipped);
  }
}

/// IDs of a page differ in their last character between the event log and the notes index, so
/// pages are matched by the first 32 characters.
String _pageKey(String id) => (id.length > 32 ? id.substring(0, 32) : id).toUpperCase();

List<ProtoMessage> _records(Uint8List? data) {
  if (data == null) return const [];
  final List<Uint8List> records;
  try {
    records = lengthDelimitedRecords(data);
  } on ProtobufFormatException catch (e) {
    throw NoteImportException('Damaged GoodNotes file: $e');
  }
  return [
    for (final record in records)
      ?ProtoMessage.tryDecode(record),
  ];
}

bool _startsWith(Uint8List data, List<int> prefix) {
  if (data.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (data[i] != prefix[i]) return false;
  }
  return true;
}

bool _isPdf(Uint8List data) => _startsWith(data, const [0x25, 0x50, 0x44, 0x46]); // %PDF

bool _isPicture(Uint8List data) =>
    _startsWith(data, const [0x89, 0x50, 0x4e, 0x47]) || _startsWith(data, const [0xff, 0xd8, 0xff]); // PNG, JPEG

/// A page's paper: a page of an attachment (PDF or picture) and the canvas size in units.
class _Layer {
  String? paperID;
  int? paperPage; // 1-based
  double? canvasWidth, canvasHeight;
}

/// A value with a version, as the event log stores page properties: the highest version wins.
class _Register {
  _Register(this.value, this.version);

  final String value;
  final int version;

  /// Reads `{1: value, 2: {1: version}}`.
  static _Register? read(ProtoMessage? message) {
    final value = message?.string(1);
    if (value == null || value.isEmpty) return null;
    return _Register(value, message!.message(2)?.integer(1) ?? 0);
  }
}

/// What `index.events.pb` says about pages. Every record is `{1: subject ID, <op>: body}`:
///
/// - op 2: layer (paper) `{4: attachment ID, 5: 1-based page in it, 8: {1: width, 2: height}}`
/// - op 54: page created `{2: page ID, 3: layer register, 4: position register}`
/// - op 3: page's layer changed `{2: page ID, 3: layer register}`
/// - op 55: page moved `{2: page ID, 3: position register}`
/// - op 56: page deleted `{2: page ID}`
/// - op 6: attachment `{1: attachment ID, 2: file ID in attachments/}`
///
/// Pages are ordered by their position keys (fractional-index strings) compared bytewise.
class _EventLog {
  final layers = <String, _Layer>{};
  final pageLayers = <String, String>{};
  final deletedPages = <String>{};
  final attachmentFiles = <String, String>{};
  final _layerRegisters = <String, _Register>{};
  final _positions = <String, _Register>{};
  final _created = <String>[];

  /// Pages not deleted, by position key, then creation order.
  List<String> get orderedPages {
    final pages = [for (final page in _created) if (!deletedPages.contains(page)) page];
    final index = {for (var i = 0; i < pages.length; i++) pages[i]: i};
    pages.sort((a, b) {
      final byKey = _compareBytes(_positions[a]?.value ?? '', _positions[b]?.value ?? '');
      return byKey != 0 ? byKey : index[a]!.compareTo(index[b]!);
    });
    return pages;
  }

  static int _compareBytes(String a, String b) {
    final n = math.min(a.length, b.length);
    for (var i = 0; i < n; i++) {
      final d = a.codeUnitAt(i) - b.codeUnitAt(i);
      if (d != 0) return d;
    }
    return a.length - b.length;
  }

  void _setRegister(Map<String, _Register> registers, String page, _Register? register) {
    if (register == null) return;
    final current = registers[page];
    if (current == null || register.version >= current.version) registers[page] = register;
  }

  static _EventLog parse(Uint8List? data) {
    final log = _EventLog();
    for (final record in _records(data)) {
      final subject = record.string(1);
      for (final op in record.fieldNumbers) {
        if (op == 1) continue;
        final body = record.message(op);
        if (body == null) continue;
        switch (op) {
          case 2 when subject != null:
            final layer = log.layers[subject] ??= _Layer();
            layer.paperID = body.string(4) ?? layer.paperID;
            layer.paperPage = body.integer(5) ?? layer.paperPage;
            final size = body.message(8);
            final w = size?.float32(1), h = size?.float32(2);
            // Sanity bounds against misread fields.
            if (w != null && h != null && w > 100 && h > 100 && w < 20000 && h < 20000) {
              layer.canvasWidth = w;
              layer.canvasHeight = h;
            }
          case 54 || 3 || 55:
            final id = body.string(2);
            if (id == null) continue;
            final page = _pageKey(id);
            if (op == 54 && !log._created.contains(page)) log._created.add(page);
            if (op == 54 || op == 3) log._setRegister(log._layerRegisters, page, _Register.read(body.message(3)));
            if (op == 54) log._setRegister(log._positions, page, _Register.read(body.message(4)));
            if (op == 55) log._setRegister(log._positions, page, _Register.read(body.message(3)));
          case 56:
            final id = body.string(2);
            if (id != null) log.deletedPages.add(_pageKey(id));
          case 6:
            final id = body.string(1), file = body.string(2);
            if (id != null && file != null) log.attachmentFiles[id] = file;
        }
      }
    }
    for (final entry in log._layerRegisters.entries) {
      log.pageLayers[entry.key] = entry.value.value;
    }
    return log;
  }
}

/// Converted content of one page, in frognotes units (mm).
typedef _PageContent = ({List<Stroke> strokes, List<ImageModel> images});

/// Element kinds (the body's only field number) that are text.
const _textKinds = {8, 12, 21};

/// Reads a page's file in `notes/`: records in pairs of a header (`1: element ID, 3: 1 if deleted,
/// 4/7: attachment ID, 16: class, 25 = pencil`) and a body: a message whose only field number is
/// the element kind (`{1: element ID, ..., 14: 1 if deleted}`). An element written again replaces its earlier version; elements are
/// drawn in file order.
_PageContent _readPage(Uint8List data, Uint8List? Function(String id) attachment, void Function(String kind) skip) {
  final elements = <String, ({int kind, ProtoMessage? header, ProtoMessage body})?>{};
  ProtoMessage? header;
  for (final record in _records(data)) {
    final fields = record.fieldNumbers.toList();
    if (fields.length != 1) {
      header = record;
      continue;
    }
    final kind = fields.single;
    final body = record.message(kind);
    final id = body?.string(1);
    if (body == null || id == null) {
      header = null;
      continue;
    }
    final deleted = header?.integer(3) == 1 || body.integer(14) == 1;
    elements[id] = deleted ? null : (kind: kind, header: header, body: body);
    header = null;
  }

  final strokes = <Stroke>[];
  final images = <ImageModel>[];
  for (final element in elements.values) {
    if (element == null) continue;
    final body = element.body;
    switch (element.kind) {
      case 7:
        final converted = _convertInk(body, element.header);
        if (converted == null) {
          skip(body.bytes(9)?.isNotEmpty ?? false ? 'shape' : 'ink');
        } else {
          strokes.addAll(converted);
        }
      case 1:
        final image = _convertImage(body, element.header, attachment);
        if (image == null) {
          skip('image');
        } else {
          images.add(image);
        }
      case 9:
        skip('shape fill');
      case 22:
        skip('connector');
      case final kind when _textKinds.contains(kind):
        skip('text');
      default:
        skip('other');
    }
  }
  return (strokes: strokes, images: images);
}

/// A point in canvas units with its full width.
typedef _InkPoint = ({double x, double y, double w});

/// Converts a kind-7 element (ink, or a shape if body field 9 holds its geometry) into strokes
/// (one per sub-path); null if its layout is unknown. Body fields: 2 Apple-LZ4 tpl blob, 4 colour
/// `{1: r, 2: g, 3: b, 4: a}` (floats 0..1, missing r/g/b 0, missing a 1), 5: 1 for highlighter,
/// 6 translation `{1: dx, 2: dy}` added to every point.
List<Stroke>? _convertInk(ProtoMessage body, ProtoMessage? header) {
  final colorMessage = body.message(4);
  final r = colorMessage?.float32(1) ?? 0, g = colorMessage?.float32(2) ?? 0;
  final b = colorMessage?.float32(3) ?? 0, a = colorMessage?.float32(4) ?? 1;
  final highlighter = body.integer(5) == 1 || a < 0.95;
  final move = body.message(6);
  final dx = move?.float32(1) ?? 0, dy = move?.float32(2) ?? 0;

  _Tpl? tpl;
  final blob = body.bytes(2);
  if (blob != null && isAppleLz4(blob)) {
    try {
      tpl = _Tpl.parse(appleLz4Decompress(blob));
    } on FormatException {
      tpl = null;
    } on Lz4FormatException {
      tpl = null;
    } on RangeError {
      tpl = null;
    }
  }

  List<List<_InkPoint>>? paths;
  var pencil = header?.integer(16) == 25;
  var shape = false;
  final geometry = body.bytes(9);
  if (geometry != null && geometry.isNotEmpty) {
    shape = true;
    paths = _shapePaths(ProtoMessage.tryDecode(geometry), tpl);
  } else if (tpl != null) {
    final ink = _inkPaths(tpl);
    paths = ink?.paths;
    pencil |= ink?.pencil ?? false;
  }
  if (paths == null) return null;

  const k = GoodnotesImporter.mmPerUnit;
  final color = Color.from(alpha: highlighter ? 1 : a.clamp(0, 1), red: r.clamp(0, 1), green: g.clamp(0, 1), blue: b.clamp(0, 1));
  return [
    for (final path in paths)
      if (path.isNotEmpty)
        Stroke(
          color: color,
          width: -1, // per-point widths
          points: [
            for (final p in path) PointModel(pos: Offset((p.x + dx) * k, (p.y + dy) * k), width: p.w * k),
          ],
          kind: shape ? StrokeKind.shape : StrokeKind.freehand,
          ink: highlighter ? StrokeInk.marker : pencil ? StrokeInk.pencil : StrokeInk.pen,
        ),
  ];
}

/// Points of a shape: body field 9 `{1: polygon {1: point {1: x, 2: y}, ...}, 15: width}`. Only
/// polygons (lines, polylines) are known; other shapes return null.
List<List<_InkPoint>>? _shapePaths(ProtoMessage? geometry, _Tpl? tpl) {
  if (geometry == null || !geometry.has(1)) return null;
  final polygon = geometry.message(1);
  if (polygon == null) return null;
  final stored = geometry.float32(15) ?? tpl?.uniformWidth;
  if (stored == null) return null;
  final w = stored * GoodnotesImporter.uniformWidthFactor;
  final points = <_InkPoint>[
    for (final point in polygon.messages(1))
      (x: point.float32(1) ?? 0, y: point.float32(2) ?? 0, w: w),
  ];
  return points.length < 2 ? null : [points];
}

/// The decompressed geometry blob: `tpl\0`, u32 length, an ASCII type signature, `\0`, then the
/// values packed little-endian without padding. Signature language: `v` u16, `u` 32 bits (a
/// float in all known layouts), `f` float, `A(T)` u32 count then that many T, `S(T...)` struct.
class _Tpl {
  _Tpl(this.signature, this.values);

  final String signature;

  /// Values in signature order: [int] for `v`, [double] for `u`/`f`, [List] for `A` and `S`.
  final List<Object> values;

  double? get uniformWidth => signature.startsWith('vu') ? values[1] as double : null;

  static _Tpl parse(Uint8List raw) {
    if (!_startsWith(raw, const [0x74, 0x70, 0x6c, 0x00])) throw const FormatException('no tpl header');
    final end = raw.indexOf(0, 8);
    if (end < 0) throw const FormatException('unterminated tpl signature');
    final signature = String.fromCharCodes(raw, 8, end);
    final (items, rest) = _parseSignature(signature, 0);
    if (rest != signature.length) throw FormatException('bad tpl signature $signature');
    final data = ByteData.sublistView(raw);
    var offset = end + 1;

    List<Object> read(List<Object> items) {
      final out = <Object>[];
      for (final item in items) {
        switch (item) {
          case 'v':
            out.add(data.getUint16(offset, Endian.little));
            offset += 2;
          case 'u' || 'f':
            out.add(data.getFloat32(offset, Endian.little));
            offset += 4;
          case ('A', final List<Object> element):
            final count = data.getUint32(offset, Endian.little);
            offset += 4;
            if (count > raw.length) throw const FormatException('tpl array too long');
            // Arrays of a single type hold the values themselves, arrays of structs lists.
            out.add([for (var i = 0; i < count; i++) _unwrap(read(element))]);
          case ('S', final List<Object> members):
            out.add(read(members));
        }
      }
      return out;
    }

    final values = read(items);
    if (offset != raw.length) throw FormatException('tpl values end at $offset of ${raw.length}');
    return _Tpl(signature, values);
  }

  static Object _unwrap(List<Object> values) => values.length == 1 ? values.single : values;

  /// Parses a signature from [start] up to a `)` or its end: `v`/`u`/`f` as strings, `A(..)` and
  /// `S(..)` as records of the letter and their items.
  static (List<Object>, int) _parseSignature(String s, int start) {
    final items = <Object>[];
    var i = start;
    while (i < s.length && s[i] != ')') {
      final c = s[i];
      if (c == 'v' || c == 'u' || c == 'f') {
        items.add(c);
        i++;
      } else if ((c == 'A' || c == 'S') && i + 1 < s.length && s[i + 1] == '(') {
        final (inner, end) = _parseSignature(s, i + 2);
        if (end >= s.length) throw FormatException('unclosed ( in $s');
        items.add((c, inner));
        i = end + 1;
      } else {
        throw FormatException('unknown tpl type ${s[i]} in $s');
      }
    }
    return (items, i);
  }
}

/// Ink paths from a tpl blob, in canvas units; null for unknown layouts. All layouts share node
/// flags (`A(v)`): bit 0 clear = move (starts a sub-path), set = quadratic segment from the
/// previous point; bit 1 = node has its own width (newer pressure layout); bit 2 = extra values.
({List<List<_InkPoint>> paths, bool pencil})? _inkPaths(_Tpl tpl) {
  final s = tpl.signature, v = tpl.values;
  List<double> floats(Object o) => [for (final x in o as List) x as double];
  List<List<double>> structs(Object o) => [for (final x in o as List) floats(x)];
  List<int> flags(Object o) => [for (final x in o as List) x as int];
  try {
    if (s.startsWith('vA(v)A(u)A(u)')) {
      return (paths: _pressurePaths(flags(v[1]), floats(v[2]), floats(v[3]), null)!, pencil: false);
    }
    if (s.startsWith('vuA(v)A(u)A(u)')) {
      return (paths: _pressurePaths(flags(v[2]), floats(v[3]), floats(v[4]), v[1] as double)!, pencil: false);
    }
    if (s.startsWith('vuA(v)A(S(uu))A(S(uuuu))')) {
      // starts (x, y), segments (cx, cy, ex, ey)
      return (paths: _uniformPaths(v[1] as double, flags(v[2]), structs(v[3]), structs(v[4]), 0, 2)!, pencil: false);
    }
    if (s.startsWith('vuA(v)A(S(uuuuu))A(S(uuuuuuuuuuu))')) {
      // starts (x, y, azimuth, altitude, pressure), segments (seed, control 5, end 5)
      return (paths: _uniformPaths(v[1] as double, flags(v[2]), structs(v[3]), structs(v[4]), 1, 6)!, pencil: true);
    }
  } on TypeError {
    return null;
  } on _LayoutMismatch {
    return null;
  }
  return null;
}

class _LayoutMismatch implements Exception {}

/// Pressure ink: flat float arrays, a move is `x, y[, r]`, a segment `cx, cy[, cr], ex, ey[, er]`
/// with r the half width. The older layout ([defaultRadius] null) always stores r; the newer one
/// only for nodes with flag bit 1, others use [defaultRadius]. Flag bit 2 adds 1 value to a move
/// and 3 to a segment (skipped).
List<List<_InkPoint>>? _pressurePaths(List<int> flags, List<double> starts, List<double> segments, double? defaultRadius) {
  final paths = <List<_InkPoint>>[];
  var si = 0, gi = 0;
  for (final flag in flags) {
    if (flag > 7) throw _LayoutMismatch();
    final own = defaultRadius == null || flag & 2 != 0;
    final extra = flag & 4 != 0;
    if (flag & 1 == 0) {
      final n = own ? 3 : 2;
      if (si + n > starts.length) throw _LayoutMismatch();
      final r = own ? starts[si + 2] : defaultRadius;
      paths.add([(x: starts[si], y: starts[si + 1], w: 2 * r)]);
      si += n + (extra ? 1 : 0);
    } else {
      final n = own ? 6 : 4;
      if (paths.isEmpty || gi + n > segments.length) throw _LayoutMismatch();
      final _InkPoint control, end;
      if (own) {
        control = (x: segments[gi], y: segments[gi + 1], w: 2 * segments[gi + 2]);
        end = (x: segments[gi + 3], y: segments[gi + 4], w: 2 * segments[gi + 5]);
      } else {
        control = (x: segments[gi], y: segments[gi + 1], w: 2 * defaultRadius);
        end = (x: segments[gi + 2], y: segments[gi + 3], w: 2 * defaultRadius);
      }
      _addQuadratic(paths.last, control, end);
      gi += n + (extra ? 3 : 0);
    }
  }
  if (si != starts.length || gi != segments.length) throw _LayoutMismatch();
  return paths;
}

/// Uniform-width ink (pen without pressure, pencil): struct arrays; a start's x, y at index 0, a
/// segment's control x, y at [controlAt] and its end's at [endAt].
List<List<_InkPoint>>? _uniformPaths(double width, List<int> flags, List<List<double>> starts, List<List<double>> segments,
    int controlAt, int endAt) {
  final w = width * GoodnotesImporter.uniformWidthFactor;
  final paths = <List<_InkPoint>>[];
  var si = 0, gi = 0;
  for (final flag in flags) {
    if (flag & 1 == 0) {
      if (si >= starts.length) throw _LayoutMismatch();
      paths.add([(x: starts[si][0], y: starts[si][1], w: w)]);
      si++;
    } else {
      if (paths.isEmpty || gi >= segments.length) throw _LayoutMismatch();
      final seg = segments[gi++];
      _addQuadratic(paths.last, (x: seg[controlAt], y: seg[controlAt + 1], w: w), (x: seg[endAt], y: seg[endAt + 1], w: w));
    }
  }
  if (si != starts.length || gi != segments.length) throw _LayoutMismatch();
  return paths;
}

/// Samples the quadratic Bézier from the path's last point through [control] to [end] (width
/// interpolated the same way), about every 2 canvas units (~0.4 mm), at most 8 points.
void _addQuadratic(List<_InkPoint> path, _InkPoint control, _InkPoint end) {
  final start = path.last;
  final length = math.sqrt(math.pow(control.x - start.x, 2) + math.pow(control.y - start.y, 2)) +
      math.sqrt(math.pow(end.x - control.x, 2) + math.pow(end.y - control.y, 2));
  final steps = (length / 2).ceil().clamp(1, 8);
  for (var i = 1; i <= steps; i++) {
    final t = i / steps, u = 1 - t;
    final a = u * u, b = 2 * u * t, c = t * t;
    path.add((
      x: a * start.x + b * control.x + c * end.x,
      y: a * start.y + b * control.y + c * end.y,
      w: a * start.w + b * control.w + c * end.w,
    ));
  }
}

/// A picture element (kind 1): header field 7 (or 4) names the attachment, body field 2 its box
/// `{1: top-left {1: x, 2: y}, 2: size {1: w, 2: h}}` in canvas units. Crop and rotation are not
/// read.
ImageModel? _convertImage(ProtoMessage body, ProtoMessage? header, Uint8List? Function(String id) attachment) {
  final id = header?.string(7) ?? header?.string(4);
  final bytes = id == null ? null : attachment(id);
  final box = body.message(2);
  final topLeft = box?.message(1), size = box?.message(2);
  if (bytes == null || !_isPicture(bytes) || topLeft == null || size == null) return null;
  const k = GoodnotesImporter.mmPerUnit;
  final w = (size.float32(1) ?? 0) * k, h = (size.float32(2) ?? 0) * k;
  if (w <= 0 || h <= 0) return null;
  return ImageModel(
    width: w,
    height: h,
    position: Offset((topLeft.float32(1) ?? 0) * k, (topLeft.float32(2) ?? 0) * k),
    rotation: 0,
    encodedBytes: bytes,
  );
}
