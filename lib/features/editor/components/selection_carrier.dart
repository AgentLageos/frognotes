import 'package:flutter/material.dart';

import 'page_widget.dart';

/// A selection being moved, drawn above all pages of the document (a page draws only inside
/// itself, and the pages below cover it), and the pages it can be dropped on.
///
/// Created by the [DocumentWidget] and found through [SelectionCarrierScope]; each page widget
/// registers itself while it is built.
class SelectionCarrier extends ChangeNotifier {
  /// The document's stack (pages and the overlay): positions of pages are measured in it.
  final GlobalKey documentKey = GlobalKey();

  final Map<int, PageWidgetState> _pages = {};

  /// The page whose selection is being moved, if any.
  PageWidgetState? _carrying;
  PageWidgetState? get carrying => _carrying;

  void register(int pageID, PageWidgetState page) => _pages[pageID] = page;

  void unregister(int pageID, PageWidgetState page) {
    if (identical(_pages[pageID], page)) _pages.remove(pageID);
    if (identical(_carrying, page)) carry(null);
  }

  /// [page] starts (or, with null, stops) moving its selection.
  void carry(PageWidgetState? page) {
    if (identical(_carrying, page)) return;
    _carrying = page;
    notifyListeners();
  }

  /// The moved selection changed (repaints the overlay).
  void changed() => notifyListeners();

  RenderBox? get _documentBox => documentKey.currentContext?.findRenderObject() as RenderBox?;

  /// Top left corner of [page] in the document's stack (in mm, like the page's own coordinates),
  /// or null if it isn't laid out.
  Offset? originOf(PageWidgetState page) {
    final document = _documentBox;
    final canvas = page.canvasBox;
    if (document == null || canvas == null || !canvas.attached) return null;
    return canvas.localToGlobal(Offset.zero, ancestor: document);
  }

  /// The page containing [point] (document's stack coordinates) and its origin, if any.
  (PageWidgetState, Offset)? pageAt(Offset point) {
    for (final page in _pages.values) {
      final origin = originOf(page);
      final size = page.canvasBox?.size;
      if (origin == null || size == null) continue;
      if ((origin & size).contains(point)) return (page, origin);
    }
    return null;
  }
}

/// Gives the pages of a document their [SelectionCarrier].
class SelectionCarrierScope extends InheritedWidget {
  const SelectionCarrierScope({super.key, required this.carrier, required super.child});

  final SelectionCarrier carrier;

  static SelectionCarrier? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SelectionCarrierScope>()?.carrier;

  @override
  bool updateShouldNotify(SelectionCarrierScope oldWidget) => !identical(carrier, oldWidget.carrier);
}

/// Paints the moved selection of [carrier] where its page is.
class CarriedSelectionPainter extends CustomPainter {
  CarriedSelectionPainter(this.carrier) : super(repaint: carrier);

  final SelectionCarrier carrier;

  @override
  void paint(Canvas canvas, Size size) {
    final page = carrier.carrying;
    if (page == null) return;
    final origin = carrier.originOf(page);
    if (origin == null) return;
    canvas.save();
    canvas.translate(origin.dx, origin.dy);
    page.paintCarriedSelection(canvas);
    canvas.restore();
  }

  @override
  bool shouldRepaint(CarriedSelectionPainter oldDelegate) => !identical(carrier, oldDelegate.carrier);
}
