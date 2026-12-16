import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frognotes/core/providers/global_providers.dart';
import 'package:frognotes/features/editor/data/document_file.dart';
import 'package:frognotes/features/editor/models/page/document_model.dart';
import 'package:frognotes/features/editor/models/page/document_view.dart';
import 'package:frognotes/features/editor/models/page/page_model.dart';
import 'package:frognotes/features/editor/models/page/point.dart';
import 'package:frognotes/features/editor/models/page/stroke.dart';
import 'package:frognotes/features/editor/rendering/mesh_page_renderer.dart' show meshRendererEnabledProvider;
import 'package:path/path.dart' as p;

/// The auto save only saves documents with unsaved changes: changed content counts, scrolling and
/// zooming (the view) and an unchanged reopened document don't.
void main() {
  late Directory dir;
  late ProviderContainer container;
  late String path;
  late PageModel page;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('auto_save_test');
    path = p.join(dir.path, 'doc.bnf');
    container = ProviderContainer();
    container.read(meshRendererEnabledProvider.notifier).set(false); //document data only
    page = PageModel(pageWidth: 210, pageHeight: 297);
    final model = DocumentModel(pages: [page], created: DateTime(2026), author: 'a', title: 't',
        pageList: [page.pageID], pageHeights: [page.pageHeight], pageWidths: [page.pageWidth]);
    await (await createDocumentFile(path, model)).close();
  });

  tearDown(() async {
    container.dispose();
    await dir.delete(recursive: true);
  });

  testWidgets('only changed content is an unsaved change', (tester) async {
    await tester.runAsync(() async {
      final docID = (await container.read(openDocumentsProvider.notifier).open(path))!;
      final notifier = container.read(documentProvider(docID).notifier);
      await notifier.loadWindowPages();
      expect(notifier.hasUnsavedChanges, isFalse, reason: 'just opened');

      notifier.view = const DocumentView(zoom: 3, x: 50, y: 80);
      expect(notifier.hasUnsavedChanges, isFalse, reason: 'zooming and scrolling only');

      final stroke = Stroke(color: Colors.black, width: 1,
          points: [PointModel(pos: const Offset(1, 1), width: 1), PointModel(pos: const Offset(9, 9), width: 1)]);
      await notifier.modifyElements(page.pageID, [stroke], [], [], []);
      expect(notifier.hasUnsavedChanges, isTrue, reason: 'a stroke was added');

      await notifier.save();
      expect(notifier.hasUnsavedChanges, isFalse, reason: 'saved');

      await notifier.undo();
      expect(notifier.hasUnsavedChanges, isTrue, reason: 'the undone stroke is still in the file');

      await notifier.insertBlankPage(1);
      await notifier.save();
      expect(notifier.hasUnsavedChanges, isFalse);

      await container.read(openDocumentsProvider.notifier).close(docID);
    });
  });
}
