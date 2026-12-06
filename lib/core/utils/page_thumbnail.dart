import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'package:frognotes/core/utils/draw_strokes.dart';
import 'package:frognotes/features/editor/models/page/page_model.dart';
import 'package:frognotes/features/editor/models/page/stroke.dart';

/// Renders the PDF page of [background] at [width] × [height] px, or null if it isn't available.
typedef RenderPdfBackground = Future<ui.Image?> Function(PdfBackground background, int width, int height);

/// Thumbnail size in pixels for a page of [pageWidth] × [pageHeight] (any unit): at most
/// [maxWidth] wide and [maxHeight] high, keeping the page's proportions.
({int width, int height, double scale}) thumbnailSize(double pageWidth, double pageHeight, {required int maxWidth, required int maxHeight}) {
  final scale = math.min(maxWidth / pageWidth, maxHeight / pageHeight);
  return (
    width: math.max(1, (pageWidth * scale).round()),
    height: math.max(1, (pageHeight * scale).round()),
    scale: scale,
  );
}

/// Paints [page] in a simplified way (page colour, PDF background, line pattern, images, text and
/// ink; no pencil grain) into a picture at most [maxWidth] × [maxHeight] px. Used by the file
/// manager's thumbnails and the editor's page grid. Null for a page without a size.
Future<ui.Image?> paintPageThumbnail(PageModel page, {required int maxWidth, required int maxHeight, RenderPdfBackground? renderPdf}) async {
  if (page.pageWidth <= 0 || page.pageHeight <= 0) return null;
  final size = thumbnailSize(page.pageWidth, page.pageHeight, maxWidth: maxWidth, maxHeight: maxHeight);
  final scale = size.scale;

  // Pictures first (async), then everything is drawn in one go.
  ui.Image? pdf;
  final background = page.pdfBackground;
  if (background != null && renderPdf != null) pdf = await renderPdf(background, size.width, size.height);
  final pictures = <({ui.Image image, Rect rect, double rotation})>[];
  for (final image in [?page.backgroundImage, ...page.images]) {
    try {
      final codec = await ui.instantiateImageCodec(image.bytes,
          targetWidth: math.max(1, (image.width * scale).ceil()), targetHeight: math.max(1, (image.height * scale).ceil()));
      final frame = await codec.getNextFrame();
      codec.dispose();
      pictures.add((image: frame.image, rect: image.position & Size(image.width, image.height), rotation: image.rotation));
    } catch (e) {
      print('page_thumbnail: an image of page ${page.pageID} could not be decoded: $e');
    }
  }

  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.scale(scale);
  final pageRect = Offset.zero & Size(page.pageWidth, page.pageHeight);
  canvas.drawRect(pageRect, Paint()..color = page.pageColor);
  if (pdf != null) {
    canvas.drawImageRect(pdf, Offset.zero & Size(pdf.width.toDouble(), pdf.height.toDouble()), pageRect,
        Paint()..filterQuality = FilterQuality.medium);
  }
  drawStrokes(canvas, page.backgroundStrokes, 1, 0);
  for (final picture in pictures) {
    final center = picture.rect.center;
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(picture.rotation);
    canvas.translate(-center.dx, -center.dy);
    canvas.drawImageRect(picture.image,
        Offset.zero & Size(picture.image.width.toDouble(), picture.image.height.toDouble()), picture.rect,
        Paint()..filterQuality = FilterQuality.medium);
    canvas.restore();
  }
  for (final figure in page.figures) {
    figure.paint(canvas);
  }
  // Markers under the text, text under the ink, as in the editor.
  drawStrokes(canvas, [for (final s in page.strokes) if (s.ink == StrokeInk.marker) s], 1, 0);
  for (final text in page.texts) {
    text.paint(canvas);
  }
  drawStrokes(canvas, [for (final s in page.strokes) if (s.ink != StrokeInk.marker) s], 1, 0);

  final picture = recorder.endRecording();
  try {
    return await picture.toImage(size.width, size.height);
  } finally {
    picture.dispose();
    pdf?.dispose();
    for (final p in pictures) {
      p.image.dispose();
    }
  }
}
