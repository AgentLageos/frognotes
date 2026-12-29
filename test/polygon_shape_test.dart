import 'dart:io';
import 'dart:math';

import 'package:frognotes/core/providers/global_providers.dart';
import 'package:frognotes/core/providers/platform_notifier.dart';
import 'package:frognotes/features/editor/components/page_widget.dart';
import 'package:frognotes/features/editor/data/document_file.dart';
import 'package:frognotes/features/editor/editing/polygon_shape.dart';
import 'package:frognotes/features/editor/models/page/document_model.dart';
import 'package:frognotes/features/editor/models/page/editor_setup.dart';
import 'package:frognotes/features/editor/models/page/page_model.dart';
import 'package:frognotes/features/editor/models/tools/shape_tool.dart';
import 'package:frognotes/features/editor/providers/editor_setup_notifier.dart';
import 'package:frognotes/features/editor/rendering/mesh_page_renderer.dart' show meshRendererEnabledProvider;
import 'package:frognotes/features/settings/models/settings.dart';
import 'package:frognotes/features/settings/providers/settings_notifier.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

bool onGrid(Offset o, double grid) {
  bool on(double v) => ((v / grid) - (v / grid).roundToDouble()).abs() < 1e-6;
  return on(o.dx) && on(o.dy);
}

double snap(double v, double grid) => (v / grid).roundToDouble() * grid;

/// Which corners must lie on the grid (closing point excluded).
const snapped = {
  ShapeShape.pentagon: [2, 3],
  ShapeShape.hexagon: [0, 2, 3, 5],
  ShapeShape.octagon: [0, 1, 2, 3, 4, 5, 6, 7],
};

class _TestSettings extends SettingsNotifier {
  @override
  Settings build() => Settings();
}

late ShapeTool _tool;

class _TestEditorSetup extends EditorSetupNotifier {
  @override
  List<EditorSetup> build() => [EditorSetup(tools: [_tool], toolIndex: 0, selectionMode: false)];
}

void main() {
  test('without a grid: the regular polygons as before', () {
    const c = Offset(50, 60);
    final pent = polygonCorners(ShapeShape.pentagon, c, 20, 20);
    expect(pent, hasLength(6));
    expect(pent.first, c + const Offset(0, -20), reason: 'point up');
    expect(pent.last, pent.first, reason: 'closed');
    final hex = polygonCorners(ShapeShape.hexagon, c, 20, 20);
    expect(hex[0].dx, closeTo(c.dx + 20 * sin(pi / 6), 1e-9));
    expect(hex[0].dy, closeTo(c.dy + 20 * cos(pi / 6), 1e-9));
    expect(hex[1].dx, closeTo(c.dx + 20, 1e-9));
    final oct = polygonCorners(ShapeShape.octagon, c, 20, 20);
    expect(oct, hasLength(9));
    for (final o in oct) {
      expect((o - c).distance, closeTo(20, 1e-9));
    }
  });

  test('with a grid the base, the flat edges and all octagon corners snap, in every drag direction', () {
    final rnd = Random(3);
    for (final grid in [1.0, 2.5, 5.0, 7.3]) {
      for (var i = 0; i < 300; i++) {
        for (final shape in snapped.keys) {
          // corner mode: two snapped points, centre in the middle (possibly half a grid step off)
          final a = Offset(snap(rnd.nextDouble() * 200, grid), snap(rnd.nextDouble() * 280, grid));
          final b = Offset(snap(rnd.nextDouble() * 200, grid), snap(rnd.nextDouble() * 280, grid));
          final half = (b - a) / 2;
          final box = polygonCorners(shape, a + half, half.dx, half.dy, grid: grid);
          // centre mode: centre on the grid, one radius
          final c = Offset(snap(rnd.nextDouble() * 200, grid), snap(rnd.nextDouble() * 280, grid));
          final r = 3 + rnd.nextDouble() * 60;
          final round = polygonCorners(shape, c, r, r, grid: grid);
          for (final (corners, what) in [(box, 'corner mode'), (round, 'centre mode')]) {
            expect(corners.last, corners.first);
            for (final k in snapped[shape]!) {
              expect(onGrid(corners[k], grid), isTrue, reason: '$shape $what corner $k at ${corners[k]}, grid $grid');
            }
          }
          if (shape == ShapeShape.hexagon) {
            expect(onGrid(round[1], grid) && onGrid(round[4], grid), isTrue, reason: 'side corners with the centre on the grid');
          }
          // still roughly the shape that was dragged: within a grid step of the unsnapped corners
          final free = polygonCorners(shape, c, r, r);
          for (var k = 0; k < free.length; k++) {
            expect((round[k] - free[k]).distance, lessThan(2 * grid), reason: '$shape corner $k');
          }
        }
      }
    }
  });

  group('drawn on a page', () {
    late Directory dir;
    late ProviderContainer container;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('polygon_shape_test');
      container = ProviderContainer(overrides: [
        platformProvider.overrideWith(() => PlatformSettingsNotifier(dir.path, dir.path)),
        settingsProvider.overrideWith(_TestSettings.new),
        editorSetupProvider.overrideWith(_TestEditorSetup.new),
      ]);
      container.read(meshRendererEnabledProvider.notifier).set(false);      //no Rust library in tests
    });

    tearDown(() async {
      container.dispose();
      await dir.delete(recursive: true);
    });

    for (final origin in ShapeOrigin.values) {
      for (final shape in snapped.keys) {
        testWidgets('$shape from the ${origin.name} snaps to the grid', (tester) async {
          _tool = ShapeTool(shape: shape, shapeOrigin: origin, snapToGrid: true, gridSize: 5);
          final page = PageModel(pageWidth: 210, pageHeight: 297);
          final path = p.join(dir.path, 'doc.bnf');
          late int docID;
          await tester.runAsync(() async {
            await (await createDocumentFile(path, DocumentModel(
              pages: [page], created: DateTime(2026), author: 'a', title: 't',
              pageList: [page.pageID], pageHeights: [page.pageHeight],
            ))).close();
            docID = (await container.read(openDocumentsProvider.notifier).open(path))!;
            await container.read(documentProvider(docID).notifier).loadWindowPages();
          });
          await tester.pumpWidget(UncontrolledProviderScope(
            container: container,
            child: MaterialApp(home: Material(child: PageWidget(docID: docID, pageIndex: 0, pageID: page.pageID))),
          ));
          await tester.pump();
          final state = tester.state<PageWidgetState>(find.byType(PageWidget));
          final topLeft = tester.getTopLeft(find.descendant(of: find.byType(PageWidget), matching: find.byType(Stack)).first);

          final g = await tester.startGesture(topLeft + const Offset(61.3, 72.1), kind: PointerDeviceKind.stylus);
          for (var i = 1; i <= 10; i++) {
            await g.moveTo(topLeft + Offset(61.3 + 4.37 * i, 72.1 + 3.71 * i));
          }
          final corners = state.activeStrokes.single.points.map((p) => p.pos).toList();
          for (final k in snapped[shape]!) {
            expect(onGrid(corners[k], 5), isTrue, reason: 'corner $k at ${corners[k]}');
          }
          await g.up();
          await tester.pump();

          await tester.pumpWidget(const SizedBox());
          await tester.runAsync(() => container.read(openDocumentsProvider.notifier).close(docID));
        });
      }
    }
  });
}
