import 'dart:async';
import 'dart:ui' as ui;

import 'package:frognotes/core/utils/page_thumbnail.dart';

import '../../models/page/document_model.dart';
import '../../models/page/page_model.dart';
import '../../providers/document_notifier.dart';
import '../../rendering/pdf_pages.dart' show PdfDocuments;

/// Thumbnails of the pages of one open document, for the page grid. Lives as long as the grid.
///
/// Pages in the loaded window are drawn from memory (and drawn again when they change); other
/// pages are read from the file without loading them into the document. One page is rendered at
/// a time, the newest request first (what the grid shows now); requests nobody wants any more are
/// skipped. A few thumbnails are kept (least recently used dropped).
class PageGridThumbnails {
  PageGridThumbnails(this.notifier, this.document);

  final DocumentNotifier notifier;

  /// The document's current state (`ref.read(documentProvider(docID))`).
  final DocumentModel Function() document;

  /// Size of a thumbnail in pixels (the page's proportions are kept).
  static const int maxWidth = 300;
  static const int maxHeight = 600;
  static const int memoryEntries = 80;

  /// Per page ID: the thumbnail and the loaded page it was drawn from (null: drawn from the file).
  /// Least recently used first. A null image: the page couldn't be drawn.
  final Map<int, ({ui.Image? image, PageModel? source})> _memory = {};
  final List<_Request> _queue = [];
  bool _running = false;
  bool _disposed = false;

  /// The cached thumbnail of [pageID] if it shows the page's current version, else null.
  /// The caller owns the returned image (a clone) and disposes it.
  ui.Image? cached(int pageID) {
    final entry = _memory.remove(pageID);
    if (entry == null) return null;
    _memory[pageID] = entry;          //most recently used
    if (!_current(pageID, entry.source)) return null;
    return entry.image?.clone();
  }

  /// The thumbnail of [pageID]; null if the page can't be drawn or nobody [wanted] it any more.
  /// The caller owns the returned image (a clone) and disposes it.
  Future<ui.Image?> thumbnail(int pageID, {required bool Function() wanted}) {
    final cached = this.cached(pageID);
    if (cached != null) return Future.value(cached);
    final request = _Request(pageID, wanted);
    _queue.add(request);
    unawaited(_pump());
    return request.completer.future;
  }

  /// Forgets all thumbnails (after undo/redo, which may change pages outside the loaded window).
  void clear() {
    for (final entry in _memory.values) {
      entry.image?.dispose();
    }
    _memory.clear();
  }

  void dispose() {
    _disposed = true;
    clear();
    for (final request in _queue) {
      request.completer.complete(null);
    }
    _queue.clear();
  }

  /// Whether a thumbnail drawn from [source] still shows page [pageID].
  bool _current(int pageID, PageModel? source) {
    final loaded = document().loadedPage(pageID);
    return loaded == null ? source == null : identical(loaded, source);
  }

  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    try {
      while (_queue.isNotEmpty && !_disposed) {
        final request = _queue.removeLast();
        final cached = this.cached(request.pageID);
        if (cached != null) {
          request.completer.complete(cached);
          continue;
        }
        if (!request.wanted()) {
          request.completer.complete(null);
          continue;
        }
        ui.Image? image;
        PageModel? source;
        try {
          source = document().loadedPage(request.pageID);
          final page = source ?? await notifier.pageForPreview(request.pageID);
          if (page != null && !_disposed) {
            final pdfs = PdfDocuments.of(notifier.docID, notifier.store);
            image = await paintPageThumbnail(page, maxWidth: maxWidth, maxHeight: maxHeight,
                renderPdf: (background, w, h) => pdfs.render(background, pageWidth: w, pageHeight: h, x: 0, y: 0, width: w, height: h));
          }
        } catch (e) {
          print('page_grid_thumbnails: page ${request.pageID}: $e');
        }
        if (_disposed) {
          image?.dispose();
          request.completer.complete(null);
          break;
        }
        _remember(request.pageID, image, source);
        request.completer.complete(image?.clone());
      }
    } finally {
      _running = false;
    }
  }

  void _remember(int pageID, ui.Image? image, PageModel? source) {
    _memory.remove(pageID)?.image?.dispose();
    _memory[pageID] = (image: image, source: source);
    while (_memory.length > memoryEntries) {
      _memory.remove(_memory.keys.first)?.image?.dispose();
    }
  }
}

class _Request {
  _Request(this.pageID, this.wanted);

  final int pageID;
  final bool Function() wanted;
  final Completer<ui.Image?> completer = Completer();
}
