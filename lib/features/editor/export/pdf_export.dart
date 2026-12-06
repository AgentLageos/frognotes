import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:frognotes/core/bnf/bnf_repository.dart';
import 'package:frognotes/src/rust/api/mesh.dart';
import 'package:frognotes/src/rust/api/pdf.dart';

import '../data/document_file.dart';
import '../models/page/image_model.dart';
import '../models/page/page_model.dart';
import '../models/page/stroke.dart';
import '../models/page/text_box_model.dart';
import '../models/page/figure_model.dart';
import '../models/page/point.dart';
import '../rendering/pdf_pages.dart' show Pdfium;

/// Thrown when an export is cancelled ([exportNoteToPdf]'s `cancelled` returned true).
class PdfExportCancelled implements Exception {
  @override
  String toString() => 'PDF export cancelled';
}

/// Exports the pages [pageList] of the `.bnf` file [repository] to a PDF at [outPath].
///
/// Each note page becomes a PDF page of the same size. The page of an imported PDF is copied as
/// it is (text stays selectable, sharp at any zoom); strokes become vector shapes with the editor's
/// geometry (see `rust/src/engine/pdf_export.rs`); images are embedded (JPEGs as they are). Text
/// boxes are drawn as pictures at [textPxPerMm] for now (fonts are not embedded). Not exported:
/// the pencil grain (plain colour at its average opacity) and annotations of imported PDFs.
///
/// The pages are first created in order (the pages of each PDF copied in one go, so the fonts and
/// pictures they share are stored once), then drawn on [batch] at a time, so memory stays low for
/// long documents. The caller makes
/// sure nothing writes the file meanwhile (for an open document: save it, then run this inside
/// `DocumentStore.exclusive`). [onProgress] is called after each page; [cancelled] is asked before
/// each page and throws [PdfExportCancelled] when it returns true. A failed or cancelled export
/// leaves no file at [outPath].
Future<void> exportNoteToPdf(
  BnfRepository repository,
  List<int> pageList,
  String outPath, {
  void Function(int done, int total)? onProgress,
  bool Function()? cancelled,
  int batch = 8,
  double textPxPerMm = 12,
}) async {
  if (!await Pdfium.ensureLoaded()) throw StateError('PDF export needs pdfium, which is not available here');
  final export = await pdfExportBegin();
  final pdfHandles = <int, Future<PdfInfo>>{};
  Future<PdfInfo> pdfOf(int blockID) => pdfHandles[blockID] ??= () {
        final data = repository.pdfData(blockID);
        if (data == null) throw StateError('a PDF of the note is missing from its file');
        return pdfOpen(path: repository.path, offset: data.offset, length: data.length);
      }();
  var saved = false;
  try {
    // 1. All pages in order (sizes and PDF pages only; strokes are skipped, not decoded), so the
    //    pages of each PDF are copied in one go.
    final plan = <ExportPlanPage>[];
    for (var start = 0; start < pageList.length; start += batch * 4) {
      final ids = pageList.sublist(start, math.min(start + batch * 4, pageList.length));
      final records = await repository.readPages(ids);
      for (final id in ids) {
        final record = records[id];
        if (record == null) throw StateError('page $id is missing from the file');
        final layout = PageModel.peekLayout(record.data);
        final background = layout.pdfBackground;
        plan.add(ExportPlanPage(
          pdfHandle: background == null ? null : (await pdfOf(background.blockID)).handle,
          pdfPage: background?.pageIndex ?? 0,
          width: layout.width,
          height: layout.height,
        ));
      }
    }
    await pdfExportPlan(export_: export, pages: plan);

    // 2. What is drawn on each page.
    var index = 0;
    for (var start = 0; start < pageList.length; start += batch) {
      final ids = pageList.sublist(start, math.min(start + batch, pageList.length));
      final records = await repository.readPages(ids);
      final pages = await decodePages(repository, [for (final id in ids) ?records[id]]);
      for (final page in pages) {
        if (cancelled?.call() ?? false) throw PdfExportCancelled();
        await pdfExportAddPage(export_: export, index: index, page: await _exportPage(page, textPxPerMm));
        index++;
        onProgress?.call(index, pageList.length);
      }
    }
    await pdfExportSave(export_: export, path: outPath);
    saved = true;
  } finally {
    if (!saved) await pdfExportDiscard(export_: export);
    for (final info in pdfHandles.values) {
      try {
        await pdfClose(handle: (await info).handle);
      } catch (_) {}
    }
  }
}

Future<ExportPage> _exportPage(PageModel page, double textPxPerMm) async => ExportPage(
      width: page.pageWidth,
      height: page.pageHeight,
      color: page.pageColor.toARGB32(),
      fromPdf: page.pdfBackground != null,
      // figure lines are vector shapes above the line pattern; their labels pictures like text
      background: _strokes([...page.backgroundStrokes, for (final figure in page.figures) ..._figureStrokes(figure)]),
      images: [for (final image in [?page.backgroundImage, ...page.images]) await _image(image)],
      texts: [
        for (final figure in page.figures)
          if (figure.drawing.labels.isNotEmpty) await _figureLabels(figure, textPxPerMm),
        for (final text in page.texts) if (text.text.trim().isNotEmpty) await _text(text, textPxPerMm),
      ],
      strokes: _strokes(page.strokes),
    );

/// Strokes with the colours they are drawn with (markers and pencil see-through).
List<MeshStroke> _strokes(List<Stroke> strokes) => [
      for (final stroke in strokes)
        if (stroke.points.isNotEmpty)
          MeshStroke(
            id: stroke.strokeID,
            color: _exportColor(stroke).toARGB32(),
            smooth: stroke.kind == StrokeKind.freehand,
            marker: stroke.isMarker,
            dashOn: stroke.dash?.on ?? 0,
            dashOff: stroke.dash?.off ?? 0,
            solidFrom: stroke.dash?.solidFrom ?? 0,
            pencil: stroke.isPencil,
            points: stroke.meshPoints,
          ),
    ];

/// The editor's colour; pencil without its grain, at the grain's average (as the editor shows it
/// before the grain texture is ready).
ui.Color _exportColor(Stroke stroke) => stroke.isPencil
    ? stroke.color.withValues(alpha: stroke.color.a * Stroke.pencilOpacity * 0.65)
    : stroke.drawColor;

/// Largest side of an embedded picture that isn't a JPEG (decoded to pixels).
const int _maxImageSide = 4096;

Future<ExportImage> _image(ImageModel image) async {
  final bytes = image.bytes;
  final isJpeg = bytes.length > 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF;
  if (isJpeg) {
    return ExportImage(jpeg: true, data: bytes, pixelWidth: 0, pixelHeight: 0,
        x: image.position.dx, y: image.position.dy, width: image.width, height: image.height, rotation: image.rotation);
  }
  final codec = await ui.instantiateImageCodec(bytes);
  final ui.Image decoded;
  try {
    decoded = (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
  var picture = decoded;
  final largest = math.max(decoded.width, decoded.height);
  if (largest > _maxImageSide) {
    final scale = _maxImageSide / largest;
    picture = await _scaled(decoded, (decoded.width * scale).round(), (decoded.height * scale).round());
    decoded.dispose();
  }
  try {
    return ExportImage(jpeg: false, data: await _rgba(picture), pixelWidth: picture.width, pixelHeight: picture.height,
        x: image.position.dx, y: image.position.dy, width: image.width, height: image.height, rotation: image.rotation);
  } finally {
    picture.dispose();
  }
}

/// A text box as a picture. Text boxes turn about their top-left corner, export pictures about
/// their centre, so the rectangle is moved to where the turned box's centre is.
Future<ExportImage> _text(TextBoxModel text, double pxPerMm) async {
  final size = text.size;
  final width = math.max(1, (size.width * pxPerMm).ceil());
  final height = math.max(1, (size.height * pxPerMm).ceil());
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.scale(pxPerMm);
  text.copyWith(position: ui.Offset.zero, rotation: 0).paint(canvas);
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  try {
    final c = math.cos(text.rotation), s = math.sin(text.rotation);
    final (hw, hh) = (size.width / 2, size.height / 2);
    final center = text.position + ui.Offset(hw * c - hh * s, hw * s + hh * c);
    return ExportImage(jpeg: false, data: await _rgba(image), pixelWidth: width, pixelHeight: height,
        x: center.dx - hw, y: center.dy - hh, width: size.width, height: size.height, rotation: text.rotation);
  } finally {
    image.dispose();
  }
}

/// The lines of [figure] as shape strokes on the page.
List<Stroke> _figureStrokes(FigureModel figure) => [
      for (final line in figure.pageLines())
        Stroke(
          color: line.color,
          width: -1,
          kind: StrokeKind.shape,
          points: [for (final p in line.points) PointModel(pos: p, width: line.width)],
        ),
    ];

/// The labels of [figure] as a picture of its box (turned about the box's centre, see [_text]).
Future<ExportImage> _figureLabels(FigureModel figure, double pxPerMm) async {
  final width = math.max(1, (figure.width * pxPerMm).ceil());
  final height = math.max(1, (figure.height * pxPerMm).ceil());
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.scale(pxPerMm);
  figure.paintContent(canvas, lines: false);
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  try {
    final center = figure.toPage(ui.Offset(figure.width / 2, figure.height / 2));
    return ExportImage(jpeg: false, data: await _rgba(image), pixelWidth: width, pixelHeight: height,
        x: center.dx - figure.width / 2, y: center.dy - figure.height / 2, width: figure.width, height: figure.height, rotation: figure.rotation);
  } finally {
    image.dispose();
  }
}

Future<ui.Image> _scaled(ui.Image image, int width, int height) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawImageRect(image, ui.Offset.zero & ui.Size(image.width.toDouble(), image.height.toDouble()),
      ui.Offset.zero & ui.Size(width.toDouble(), height.toDouble()), ui.Paint()..filterQuality = ui.FilterQuality.medium);
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(width, height);
  } finally {
    picture.dispose();
  }
}

Future<Uint8List> _rgba(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
  if (data == null) throw StateError('could not read the pixels of a picture');
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}
