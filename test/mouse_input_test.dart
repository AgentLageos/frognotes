import 'dart:io';

import 'package:frognotes/core/providers/global_providers.dart';
import 'package:frognotes/core/providers/platform_notifier.dart';
import 'package:frognotes/features/editor/components/page_widget.dart';
import 'package:frognotes/features/editor/data/document_file.dart';
import 'package:frognotes/features/editor/editing/line_curve.dart';
import 'package:frognotes/features/editor/models/page/document_model.dart';
import 'package:frognotes/features/editor/models/page/editor_setup.dart';
import 'package:frognotes/features/editor/models/page/page_model.dart';
import 'package:frognotes/features/editor/models/page/point.dart';
import 'package:frognotes/features/editor/models/page/stroke.dart';
import 'package:frognotes/features/editor/models/tools/line_tool.dart';
import 'package:frognotes/features/editor/models/tools/selection_tool.dart';
import 'package:frognotes/features/editor/models/tools/tool.dart';
import 'package:frognotes/features/editor/providers/editor_setup_notifier.dart';
import 'package:frognotes/features/editor/rendering/mesh_page_renderer.dart' show meshRendererEnabledProvider;
import 'package:frognotes/features/settings/models/settings.dart';
import 'package:frognotes/features/settings/providers/settings_notifier.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Desktop: the mouse acts like a finger (for tools with finger drawing on) and can move and
/// resize selections, draw arcs and drag the handles of sine/zigzag curves.

class _TestSettings extends SettingsNotifier {
  @override
  Settings build() => Settings();
}

late Tool _tool;

class _TestEditorSetup extends EditorSetupNotifier {
  @override
  List<EditorSetup> build() => [EditorSetup(tools: [_tool], toolIndex: 0, selectionMode: false)];
}

const _mouse = PointerDeviceKind.mouse;

void main() {
  late Directory dir;
  late ProviderContainer container;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('mouse_input_test');
    await Directory(p.join(dir.path, 'config')).create();       //committing a curve saves the tool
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

  /// Opens a one-page document with [strokes]; returns its id, the page and the page origin.
  Future<(int, PageModel, Offset, PageWidgetState)> openPage(WidgetTester tester, List<Stroke> strokes) async {
    final page = PageModel(pageWidth: 210, pageHeight: 297, strokes: strokes);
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
    final origin = tester.getTopLeft(find.descendant(of: find.byType(PageWidget), matching: find.byType(Stack)).first);
    return (docID, page, origin, state);
  }

  Future<void> close(WidgetTester tester, int docID) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => container.read(openDocumentsProvider.notifier).close(docID));
  }

  Future<void> mouseDrag(WidgetTester tester, Offset origin, List<Offset> path) async {
    final g = await tester.startGesture(origin + path.first, kind: _mouse);
    await tester.pump();
    for (final pos in path.skip(1)) {
      await g.moveTo(origin + pos);
    }
    await g.up();
    await tester.pump();
  }

  List<Stroke> twoLines() => [
        for (final y in [40.0, 60.0])
          Stroke(color: Colors.black, width: -1, points: [for (var x = 40.0; x <= 80; x += 2) PointModel(pos: Offset(x, y), width: 0.5)]),
      ];

  testWidgets('a selection is moved with the mouse', (tester) async {
    _tool = SelectionTool(finger: true);
    final strokes = twoLines();
    final (docID, _, origin, state) = await openPage(tester, strokes);

    await mouseDrag(tester, origin, const [Offset(30, 30), Offset(90, 30), Offset(90, 70), Offset(30, 70), Offset(30, 31)]);
    expect(state.selectionActive, isTrue);

    await mouseDrag(tester, origin, [for (var i = 0; i <= 10; i++) Offset(50 + 2.0 * i, 52 + 1.0 * i)]);
    for (var s = 0; s < 2; s++) {
      expect(state.activeStrokes[s].points.first.pos.dx, closeTo(strokes[s].points.first.pos.dx + 20, 1e-9));
      expect(state.activeStrokes[s].points.first.pos.dy, closeTo(strokes[s].points.first.pos.dy + 10, 1e-9));
    }
    await close(tester, docID);
  });

  testWidgets('a selection is resized with the mouse (side handle)', (tester) async {
    _tool = SelectionTool(finger: true);
    final strokes = twoLines();
    final (docID, _, origin, state) = await openPage(tester, strokes);

    await mouseDrag(tester, origin, const [Offset(30, 30), Offset(90, 30), Offset(90, 70), Offset(30, 70), Offset(30, 31)]);
    expect(state.selectionActive, isTrue);
    final outline = state.selectionStrokes.last.points.map((p) => p.pos).toList();
    final handle = (outline[3] + outline[2]) / 2;
    await mouseDrag(tester, origin, [for (var i = 0; i <= 5; i++) handle + Offset(2.0 * i, 0)]);

    final width = state.activeStrokes[0].points.last.pos.dx - state.activeStrokes[0].points.first.pos.dx;
    expect(width, greaterThan(45), reason: 'was 40 mm wide, dragged 10 mm wider');
    await close(tester, docID);
  });

  testWidgets('an arc is drawn with the mouse and committed by a click away', (tester) async {
    _tool = LineTool(line: LineType.arc, arcMode: ArcMode.center, finger: true);
    final (docID, page, origin, state) = await openPage(tester, []);

    // centre at (100, 100), radius 30
    await mouseDrag(tester, origin, const [Offset(100, 100), Offset(115, 100), Offset(130, 100)]);
    // along the circle from 0° to 90°
    await mouseDrag(tester, origin, [
      for (var a = 0; a <= 90; a += 10) const Offset(100, 100) + Offset.fromDirection(a * 3.14159265 / 180, 30),
    ]);
    expect(state.activeStrokes, hasLength(1), reason: 'the arc is shown');

    await mouseDrag(tester, origin, const [Offset(20, 250)]);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    final stored = container.read(documentProvider(docID)).loadedPage(page.pageID)!;
    expect(stored.strokes, hasLength(1), reason: 'the arc was committed');
    for (final pt in stored.strokes.single.points) {
      expect((pt.pos - const Offset(100, 100)).distance, closeTo(30, 1));
    }
    await close(tester, docID);
  });

  testWidgets('a sine handle is dragged with the mouse', (tester) async {
    final tool = LineTool(line: LineType.sine, finger: true);
    _tool = tool;
    final (docID, page, origin, state) = await openPage(tester, []);

    await mouseDrag(tester, origin, [for (var x = 40.0; x <= 140; x += 10) Offset(x, 100)]);
    expect(state.activeStrokes, hasLength(1), reason: 'the curve stays open with its handles');

    final curve = LineCurve.start(tool, const Offset(40, 100), Colors.black, 0.4).copyWith(start: const Offset(40, 100), end: const Offset(140, 100));
    final amplitude = curve.handles()[CurveHandle.amplitude]!;
    final away = (amplitude - const Offset(40, 100)).dy.sign;        // the crest's side of the line
    await mouseDrag(tester, origin, [for (var i = 0; i <= 4; i++) amplitude + Offset(0, away * i)]);

    final points = state.activeStrokes.single.points.map((p) => p.pos).toList();
    final xs = points.map((p) => p.dx);
    expect(xs.reduce((a, b) => a < b ? a : b), closeTo(40, 0.5), reason: 'the line keeps its start');
    expect(xs.reduce((a, b) => a > b ? a : b), closeTo(140, 0.5), reason: 'and its end');
    final height = points.map((p) => (p.dy - 100).abs()).reduce((a, b) => a > b ? a : b);
    expect(height, closeTo(7, 0.3), reason: 'amplitude 3 mm dragged 4 mm higher');

    await mouseDrag(tester, origin, const [Offset(20, 250)]);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    expect(container.read(documentProvider(docID)).loadedPage(page.pageID)!.strokes, hasLength(1));
    await close(tester, docID);
  });
}
