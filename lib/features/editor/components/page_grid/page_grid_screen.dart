import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:frognotes/core/providers/global_providers.dart';
import 'package:frognotes/l10n/app_localizations.dart';

import 'page_grid_thumbnails.dart';

/// All pages of a document as thumbnails (opened from the editor's top bar).
///
/// Tap a page: back to the editor at that page (the route's result is its position in the page
/// list). Hold and drag a page onto another one: the page moves to that position. Each page has a
/// menu to duplicate it, insert a blank page after it or delete it. Every change is one undo
/// step; undo and redo are in the app bar.
class PageGridScreen extends ConsumerStatefulWidget {
  const PageGridScreen({super.key, required this.docID});

  final int docID;

  @override
  ConsumerState<PageGridScreen> createState() => _PageGridScreenState();
}

class _PageGridScreenState extends ConsumerState<PageGridScreen> {
  late final PageGridThumbnails _thumbnails = PageGridThumbnails(
      ref.read(documentProvider(widget.docID).notifier), () => ref.read(documentProvider(widget.docID)));
  final ScrollController _scroll = ScrollController();
  final GlobalKey _gridKey = GlobalKey();

  /// Page being dragged, and the page it would land on.
  int? _dragging;
  int? _target;
  Timer? _autoScroll;
  double _autoScrollSpeed = 0;

  /// Largest width of a page tile; the grid fits as many columns as it can.
  static const double tileExtent = 170;

  @override
  void dispose() {
    _autoScroll?.cancel();
    _scroll.dispose();
    _thumbnails.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final doc = ref.watch(documentProvider(widget.docID));
    final notifier = ref.read(documentProvider(widget.docID).notifier);
    final pageList = doc.pageList;

    return Scaffold(
      appBar: AppBar(
        title: Text('${l10n.pages} (${pageList.length})'),
        actions: [
          IconButton(
            icon: const Icon(Icons.undo),
            onPressed: doc.commandIndex > 0 ? () => _undoRedo(notifier.undo) : null,
          ),
          IconButton(
            icon: const Icon(Icons.redo),
            onPressed: doc.commandIndex < doc.commands.length ? () => _undoRedo(notifier.redo) : null,
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(l10n.page_grid_hint, style: Theme.of(context).textTheme.bodySmall),
          ),
          Expanded(
            child: Listener(
              onPointerMove: _dragging == null ? null : (event) => _autoScrollNear(event.position),
              onPointerUp: (_) => _stopAutoScroll(),
              onPointerCancel: (_) => _stopAutoScroll(),
              child: GridView.builder(
                key: _gridKey,
                controller: _scroll,
                padding: const EdgeInsets.all(12),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: tileExtent,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: 0.62,
                ),
                itemCount: pageList.length,
                itemBuilder: (context, index) => _tile(context, index, pageList[index], doc.currentPageIndex == index,
                    pageList.length, doc.pageWidths, doc.pageHeights),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _undoRedo(Future<void> Function() action) async {
    await action();
    if (!mounted) return;
    // Undo/redo can change pages outside the loaded window: draw everything again.
    setState(_thumbnails.clear);
  }

  Widget _tile(BuildContext context, int index, int pageID, bool current, int pageCount, List<double> widths, List<double> heights) {
    final l10n = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final aspect = index < widths.length && index < heights.length && heights[index] > 0 ? widths[index] / heights[index] : 210 / 297;
    final notifier = ref.read(documentProvider(widget.docID).notifier);

    final thumbnail = _PageThumbnail(key: ValueKey(pageID), pageID: pageID, aspect: aspect, thumbnails: _thumbnails);
    final highlighted = _target == pageID && _dragging != pageID;

    final tile = Column(
      children: [
        Expanded(
          child: Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: highlighted ? colors.tertiary : current ? colors.primary : Colors.transparent,
                width: 3,
              ),
            ),
            child: Opacity(opacity: _dragging == pageID ? 0.3 : 1, child: thumbnail),
          ),
        ),
        SizedBox(
          height: 32,
          child: Row(
            children: [
              const SizedBox(width: 6),
              Expanded(
                child: Text(l10n.page_number(index + 1),
                    style: TextStyle(fontWeight: current ? FontWeight.bold : FontWeight.normal), overflow: TextOverflow.ellipsis),
              ),
              PopupMenuButton<String>(
                padding: EdgeInsets.zero,
                icon: const Icon(Icons.more_vert, size: 20),
                onSelected: (value) {
                  switch (value) {
                    case 'duplicate':
                      unawaited(notifier.duplicatePage(pageID));
                    case 'insert':
                      unawaited(notifier.insertBlankPage(index + 1));
                    case 'delete':
                      unawaited(notifier.modifyPages([], [], [pageID]));
                  }
                },
                itemBuilder: (context) => [
                  PopupMenuItem(value: 'duplicate', child: ListTile(leading: const Icon(Icons.copy), title: Text(l10n.page_duplicate))),
                  PopupMenuItem(value: 'insert', child: ListTile(leading: const Icon(Icons.note_add), title: Text(l10n.page_insert_after))),
                  // A document keeps at least one page.
                  PopupMenuItem(value: 'delete', enabled: pageCount > 1,
                      child: ListTile(leading: const Icon(Icons.delete), title: Text(l10n.page_delete))),
                ],
              ),
            ],
          ),
        ),
      ],
    );

    return DragTarget<int>(
      onWillAcceptWithDetails: (details) {
        if (_target != pageID) setState(() => _target = pageID);
        return details.data != pageID;
      },
      onLeave: (_) {
        if (_target == pageID) setState(() => _target = null);
      },
      onAcceptWithDetails: (details) {
        setState(() => _target = null);
        final to = ref.read(documentProvider(widget.docID)).pageList.indexOf(pageID);
        if (to != -1) unawaited(notifier.movePage(details.data, to));
      },
      builder: (context, candidates, rejected) => LongPressDraggable<int>(
        data: pageID,
        onDragStarted: () => setState(() => _dragging = pageID),
        onDragEnd: (_) => setState(() {
          _dragging = null;
          _target = null;
          _stopAutoScroll();
        }),
        feedback: Material(
          elevation: 6,
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(
            width: tileExtent * 0.8,
            height: tileExtent * 0.8 / aspect,
            child: _PageThumbnail(pageID: pageID, aspect: aspect, thumbnails: _thumbnails),
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => Navigator.of(context).pop(index),
          child: tile,
        ),
      ),
    );
  }

  /// Scrolls the grid while a page is dragged near its top or bottom edge.
  void _autoScrollNear(Offset position) {
    final box = _gridKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final local = box.globalToLocal(position);
    const edge = 80.0;
    const maxSpeed = 18.0;
    if (local.dy < edge) {
      _autoScrollSpeed = -maxSpeed * (1 - local.dy.clamp(0, edge) / edge);
    } else if (local.dy > box.size.height - edge) {
      _autoScrollSpeed = maxSpeed * (1 - (box.size.height - local.dy).clamp(0, edge) / edge);
    } else {
      _autoScrollSpeed = 0;
    }
    if (_autoScrollSpeed == 0) {
      _autoScroll?.cancel();
      _autoScroll = null;
    } else {
      _autoScroll ??= Timer.periodic(const Duration(milliseconds: 16), (_) {
        if (!_scroll.hasClients) return;
        final position = _scroll.position;
        _scroll.jumpTo((position.pixels + _autoScrollSpeed).clamp(position.minScrollExtent, position.maxScrollExtent));
      });
    }
  }

  void _stopAutoScroll() {
    _autoScroll?.cancel();
    _autoScroll = null;
    _autoScrollSpeed = 0;
  }
}

/// One page's thumbnail, in the page's proportions; a plain page shape until it is drawn.
class _PageThumbnail extends StatefulWidget {
  const _PageThumbnail({super.key, required this.pageID, required this.aspect, required this.thumbnails});

  final int pageID;
  final double aspect;
  final PageGridThumbnails thumbnails;

  @override
  State<_PageThumbnail> createState() => _PageThumbnailState();
}

class _PageThumbnailState extends State<_PageThumbnail> {
  ui.Image? _image;

  @override
  Widget build(BuildContext context) {
    // A thumbnail of an out-of-date version (the page changed or the grid was cleared) is replaced.
    final cached = widget.thumbnails.cached(widget.pageID);
    if (cached != null) {
      _image?.dispose();
      _image = cached;
    } else {
      _request();
    }
    final image = _image;
    return Center(
      child: AspectRatio(
        aspectRatio: widget.aspect,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.white,
            boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 3, offset: Offset(0, 1))],
          ),
          child: image == null ? null : RawImage(image: image, fit: BoxFit.fill),
        ),
      ),
    );
  }

  bool _requested = false;

  void _request() {
    if (_requested) return;
    _requested = true;
    widget.thumbnails.thumbnail(widget.pageID, wanted: () => mounted).then((image) {
      _requested = false;
      if (!mounted) {
        image?.dispose();
        return;
      }
      if (image == null) return;
      setState(() {
        _image?.dispose();
        _image = image;
      });
    });
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }
}
