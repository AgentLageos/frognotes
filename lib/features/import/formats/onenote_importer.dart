import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/painting.dart' show Color, Offset;

import '../../../src/rust/api/onenote.dart';
import '../../editor/models/page/image_model.dart';
import '../../editor/models/page/page_model.dart';
import '../../editor/models/page/point.dart';
import '../../editor/models/page/stroke.dart';
import '../../editor/models/page/text_box_model.dart';
import '../note_importer.dart';

/// Microsoft OneNote sections (`.one`, desktop and OneDrive formats) and notebook packages
/// (`.onepkg`, all sections one after another).
///
/// The file is read by the Rust library (`rust/src/engine/onenote.rs`, the `onenote_parser`
/// crate), which also lays out the pages in mm; [convertOnenote] makes frognotes pages of that.
/// OneNote pages have no fixed size, so every page is as large as its content, at least A4.
///
/// Converted: ink (pen, highlighter), pictures, typed text as text boxes (size and colour kept;
/// lists get bullets, tables become `|`-separated rows), page titles. Text inside note
/// containers is not laid out like OneNote does it: its height is estimated, so pictures and ink
/// inside a container can end up a little higher or lower relative to the text. Left out
/// (counted in [ImportedNote.skipped]): attached files, pictures in formats other than PNG,
/// JPEG, GIF, BMP and WebP.
class OnenoteImporter extends NoteFormatImporter {
  const OnenoteImporter();

  @override
  String get formatName => 'OneNote';

  @override
  List<String> get extensions => const ['.one', '.onepkg'];

  /// Not used: OneNote files are read by the Rust library from their path ([importFile]).
  @override
  ImportedNote convert(Uint8List bytes, {required String title}) =>
      throw UnsupportedError('OneNote files are imported with importFile');

  @override
  Future<ImportedNote> importFile(String path, {required String title}) async {
    final OnenoteNote note;
    try {
      note = await onenoteRead(path: path);
    } on String catch (message) {
      throw NoteImportException(message);
    }
    return Isolate.run(() => convertOnenote(note, title: title), debugName: 'importOnenote');
  }
}

/// Frognotes pages of a OneNote [note] as read by the Rust library.
ImportedNote convertOnenote(OnenoteNote note, {required String title}) {
  if (note.pages.isEmpty) throw NoteImportException('The OneNote file has no pages');
  final pages = [
    for (final page in note.pages)
      PageModel(
        pageWidth: page.width,
        pageHeight: page.height,
        strokes: [for (final stroke in page.strokes) ?_stroke(stroke)],
        images: [
          for (final image in page.images)
            ImageModel(
              width: image.width,
              height: image.height,
              position: Offset(image.x, image.y),
              rotation: 0,
              encodedBytes: image.bytes,
            ),
        ],
        texts: [
          for (final text in page.texts)
            TextBoxModel(
              position: Offset(text.x, text.y),
              width: text.width,
              text: text.text,
              fontSize: text.fontSize,
              color: Color(text.color),
            ),
        ],
      ),
  ];
  return ImportedNote(
    title: title,
    pages: pages,
    skipped: {for (final s in note.skipped) s.kind: s.count},
  );
}

Stroke? _stroke(OnenoteStroke stroke) {
  final p = stroke.points;
  if (p.length < 2) return null;
  return Stroke(
    color: Color(stroke.color),
    width: -1, // per-point widths
    points: [
      for (var i = 0; i + 1 < p.length; i += 2) PointModel(pos: Offset(p[i], p[i + 1]), width: stroke.width),
    ],
    ink: stroke.marker ? StrokeInk.marker : StrokeInk.pen,
  );
}
