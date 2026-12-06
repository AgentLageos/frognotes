import 'package:flutter/material.dart';

import 'page_widget.dart';
import 'selection_carrier.dart';
import 'page_widget_frame.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frognotes/core/providers/global_providers.dart';
import 'package:frognotes/core/utils/perf_log.dart';

class DocumentWidget extends ConsumerStatefulWidget {

  const DocumentWidget({
    super.key,
    required this.docID,
  });

  final int docID;

  @override
  ConsumerState<DocumentWidget> createState() => DocumentWidgetState();
}

class DocumentWidgetState extends ConsumerState<DocumentWidget> {

  List<GlobalKey<PageWidgetState>> pageKeys = [];
  List<PageWidgetFrame> pages = [];
  List<int> pageIndexes = [];


  @override
  void initState() {
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    PerfLog.count('document build');

    final doc = ref.watch(documentProvider(widget.docID));
    final pages = doc.pages;


    // The pages, and above them a selection being moved, so it stays visible over other pages
    // (it can be dropped on another page).
    return SelectionCarrierScope(
      carrier: _carrier,
      child: Stack(
        key: _carrier.documentKey,
        fit: StackFit.passthrough,
        children: [
          Column(
            children: [
              // Space of the pages above the loaded window; marked red in debug mode.
              SizedBox(height: doc.placeholderHeight, width: 100, child:
                ref.watch(settingsProvider.select((s) => s.debugMode)) ? const ColoredBox(color: Colors.red) : null,
              ),

              for (int i = 0; i < pages.length; i++)
                PageWidgetFrame(
                  key: ValueKey(pages[i].pageID),
                  child: PageWidget(docID: widget.docID, pageIndex: i, pageID: pages[i].pageID),
                ),
            ],
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(child: CustomPaint(painter: CarriedSelectionPainter(_carrier))),
            ),
          ),
        ],
      ),
    );
  }

  final SelectionCarrier _carrier = SelectionCarrier();

  @override
  void dispose() {
    _carrier.dispose();
    pages.clear();
    pageKeys.clear();
    super.dispose();
  }


}