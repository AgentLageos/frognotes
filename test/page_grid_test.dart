import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:frognotes/core/bnf/bnf_repository.dart';
import 'package:frognotes/core/providers/global_providers.dart';
import 'package:frognotes/features/editor/components/page_grid/page_grid_screen.dart';
import 'package:frognotes/features/editor/data/document_file.dart';
import 'package:frognotes/features/editor/models/page/document_model.dart';
import 'package:frognotes/features/editor/models/page/page_model.dart';
import 'package:frognotes/features/editor/models/page/point.dart';
import 'package:frognotes/features/editor/models/page/stroke.dart';
import 'package:frognotes/features/editor/rendering/mesh_page_renderer.dart' show meshRendererEnabledProvider;
import 'package:frognotes/features/editor/rendering/tile_renderer.dart';
import 'package:frognotes/l10n/app_localizations.dart';

/// Page grid: moving, duplicating and inserting pages through [DocumentNotifier] (with undo/redo
/// and a reload of the file), and the grid screen itself.

void main() {
  late Directory dir;
  late ProviderContainer container;
  late String path;
  late List<PageModel> pages; // A, B, C, D (heights 100, 200, 300, 400)
  late int docID;

  DocumentModel doc() => container.read(documentProvider(docID));
  DocumentNotifier notifierOf() => container.read(documentProvider(docID).notifier);
  List<int> ids(List<int> indexes) => [for (final i in indexes) pages[i].pageID];

  Future<void> open() async {
    docID = (await container.read(openDocumentsProvider.notifier).open(path))!;
  }

  Future<void> settle() async {
    final renderer = container.read(tileRendererProvider);
    for (var i = 0; i < 200 && !renderer.isIdle; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    await container.read(openDocumentsProvider.notifier).close(docID);
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }

  /// Alternates real time and pumps (about 3 s at most), so async work started in the widget
  /// tree (file reads, decoding, drawing) can finish.
  Future<void> renderThumbnails(WidgetTester tester) async {
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
  }

  Stroke stroke() => Stroke(color: Colors.black, width: 1, points: [PointModel(pos: const Offset(5, 5), width: 1)]);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('page_grid_test');
    path = p.join(dir.path, 'doc.bnf');
    pages = [
      for (final h in [100.0, 200.0, 300.0, 400.0]) PageModel(pageWidth: 210, pageHeight: h, strokes: [stroke()]),
    ];
    final model = DocumentModel(
      pages: pages,
      created: DateTime(2026),
      author: 'a',
      title: 't',
      pageList: [for (final page in pages) page.pageID],
      pageHeights: [for (final page in pages) page.pageHeight],
    );
    await (await createDocumentFile(path, model)).close();
    container = ProviderContainer();
    container.read(meshRendererEnabledProvider.notifier).set(false);
  });

  tearDown(() async {
    container.dispose();
    await dir.delete(recursive: true);
  });

  testWidgets('move a page forward and back, undo, redo', (tester) async {
    await tester.runAsync(() async {
      await open();
      final notifier = notifierOf();

      await notifier.movePage(pages[0].pageID, 2);
      expect(doc().pageList, ids([1, 2, 0, 3]));
      expect(doc().pageHeights, [200, 300, 100, 400]);
      // The current page stays page A (now third).
      expect(doc().currentPageID, pages[0].pageID);
      expect(doc().currentPageIndex, 2);

      await notifier.movePage(pages[3].pageID, 0);
      expect(doc().pageList, ids([3, 1, 2, 0]));
      expect(doc().pageHeights, [400, 200, 300, 100]);

      await notifier.undo();
      expect(doc().pageList, ids([1, 2, 0, 3]));
      await notifier.undo();
      expect(doc().pageList, ids([0, 1, 2, 3]));
      expect(doc().pageHeights, [100, 200, 300, 400]);
      await notifier.redo();
      expect(doc().pageList, ids([1, 2, 0, 3]));
      await settle();
    });
  });

  testWidgets('a moved page order is saved', (tester) async {
    await tester.runAsync(() async {
      await open();
      await notifierOf().movePage(pages[3].pageID, 1);
      await settle();

      final repo = await BnfRepository.open(path);
      expect(repo.metadata['pageList'], ids([0, 3, 1, 2]));
      expect(repo.metadata['pageHeights'], [100, 400, 200, 300]);
      await repo.close();

      // Reopened: same order, every page with its content.
      await open();
      expect(doc().pageList, ids([0, 3, 1, 2]));
      for (final i in [0, 1, 2, 3]) {
        await notifierOf().setCurrentPageIndex(i);
        await notifierOf().loadWindowPages();
        final page = doc().loadedPage(doc().pageList[i])!;
        expect(page.pageHeight, doc().pageHeights[i]);
        expect(page.strokes, hasLength(1));
      }
      await settle();
    });
  });

  testWidgets('moving a page that is not loaded', (tester) async {
    await tester.runAsync(() async {
      await open(); // window: A, B
      final notifier = notifierOf();
      expect(doc().loadedPage(pages[3].pageID), isNull);

      await notifier.movePage(pages[3].pageID, 0);
      expect(doc().pageList, ids([3, 0, 1, 2]));
      await notifier.loadWindowPages();
      // The window follows the current page (A, now second): D, A, B are loaded.
      expect(doc().loadedPage(pages[3].pageID)!.strokes, hasLength(1));
      await settle();
    });
  });

  testWidgets('duplicate a page: a copy with new IDs right after it, undoable', (tester) async {
    await tester.runAsync(() async {
      await open();
      final notifier = notifierOf();

      await notifier.duplicatePage(pages[1].pageID);
      expect(doc().pageList, hasLength(5));
      expect(doc().pageList[1], pages[1].pageID);
      final copyID = doc().pageList[2];
      expect(copyID, isNot(pages[1].pageID));
      expect(doc().pageHeights, [100, 200, 200, 300, 400]);

      await notifier.setCurrentPageIndex(2);
      await notifier.loadWindowPages();
      final original = doc().loadedPage(pages[1].pageID)!;
      final copy = doc().loadedPage(copyID)!;
      expect(copy.strokes, hasLength(1));
      expect(copy.strokes.first.strokeID, isNot(original.strokes.first.strokeID));
      expect(copy.strokes.first.points.first.pos, original.strokes.first.points.first.pos);

      await notifier.undo();
      expect(doc().pageList, ids([0, 1, 2, 3]));
      await notifier.redo();
      expect(doc().pageList[2], copyID);
      await settle();

      final repo = await BnfRepository.open(path);
      expect(repo.metadata['pageList'], [pages[0].pageID, pages[1].pageID, copyID, pages[2].pageID, pages[3].pageID]);
      await repo.close();
    });
  });

  testWidgets('duplicate a page that is not loaded', (tester) async {
    await tester.runAsync(() async {
      await open();
      final notifier = notifierOf();
      await notifier.duplicatePage(pages[3].pageID);
      final copyID = doc().pageList[4];
      await notifier.setCurrentPageIndex(4);
      await notifier.loadWindowPages();
      expect(doc().loadedPage(copyID)!.strokes, hasLength(1));
      expect(doc().loadedPage(copyID)!.pageHeight, 400);
      await settle();
    });
  });

  testWidgets('insert a blank page', (tester) async {
    await tester.runAsync(() async {
      await open();
      final notifier = notifierOf();
      await notifier.insertBlankPage(1);
      expect(doc().pageList, hasLength(5));
      expect(doc().pageList[0], pages[0].pageID);
      expect(doc().pageList[2], pages[1].pageID);
      await notifier.undo();
      expect(doc().pageList, ids([0, 1, 2, 3]));
      await settle();
    });
  });

  testWidgets('page preview reads pages that are not loaded without loading them', (tester) async {
    await tester.runAsync(() async {
      await open();
      final notifier = notifierOf();
      final preview = await notifier.pageForPreview(pages[3].pageID);
      expect(preview!.strokes, hasLength(1));
      expect(doc().loadedPage(pages[3].pageID), isNull);
      await settle();
    });
  });

  testWidgets('grid shows every page; tapping one returns its position', (tester) async {
    late int? result;
    // Create the document's state outside the widget tree's fake zone (its saves and loads would
    // otherwise wait for pumps that never come while the test closes it in real time).
    await tester.runAsync(() async {
      await open();
      await notifierOf().loadWindowPages();
    });
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await Navigator.of(context).push<int>(MaterialPageRoute(builder: (_) => PageGridScreen(docID: docID)));
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('Pages (4)'), findsOneWidget);
    for (var i = 1; i <= 4; i++) {
      expect(find.text('Page $i'), findsOneWidget);
    }
    // Let the thumbnails render. They read the file (real I/O) and continue in the test's fake
    // zone, so real time and pumps take turns until all four are drawn.
    await renderThumbnails(tester);
    expect(find.byType(RawImage), findsNWidgets(4));

    await tester.tap(find.text('Page 3'));
    await tester.pumpAndSettle();
    expect(result, 2);
    // The grid read the file from the widget tree's fake zone, so the file's operation queue
    // continues there: close while pumping, not inside runAsync alone.
    var closed = false;
    unawaited(container.read(openDocumentsProvider.notifier).close(docID).then((_) => closed = true));
    for (var i = 0; i < 100 && !closed; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(closed, isTrue);
  });
}
