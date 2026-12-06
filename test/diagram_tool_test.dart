import 'dart:math' as math;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frognotes/core/providers/global_providers.dart';
import 'package:frognotes/core/providers/platform_notifier.dart';
import 'package:frognotes/features/editor/components/page_widget.dart';
import 'package:frognotes/features/editor/data/document_file.dart';
import 'package:frognotes/features/editor/figures/figure_kinds.dart';
import 'package:frognotes/features/editor/models/page/document_model.dart';
import 'package:frognotes/features/editor/models/page/editor_setup.dart';
import 'package:frognotes/features/editor/models/page/figure_model.dart';
import 'package:frognotes/features/editor/models/page/page_model.dart';
import 'package:frognotes/features/editor/models/tools/diagram_tool.dart';
import 'package:frognotes/features/editor/models/tools/eraser_tool.dart';
import 'package:frognotes/features/editor/models/tools/laser_tool.dart';
import 'package:frognotes/features/editor/models/tools/pen_tool.dart';
import 'package:frognotes/features/editor/models/tools/selection_tool.dart';
import 'package:frognotes/features/editor/providers/editor_setup_notifier.dart';
import 'package:frognotes/features/editor/rendering/mesh_page_renderer.dart' show meshRendererEnabledProvider;
import 'package:frognotes/features/settings/models/settings.dart';
import 'package:frognotes/features/settings/providers/settings_notifier.dart';
import 'package:path/path.dart' as p;

/// Diagrams: figures (the generic page element), the diagram kinds and the diagram tool.

class _TestSettings extends SettingsNotifier {
  @override
  Settings build() => Settings();
}

/// Tools: 0 diagram, 1 eraser, 2 selection.
class _TestEditorSetup extends EditorSetupNotifier {
  @override
  List<EditorSetup> build() => [EditorSetup(tools: [DiagramTool(), EraserTool(width: 3), SelectionTool()], toolIndex: 0, selectionMode: true)];

  void select(int index) => state = [state[0].copyWith(toolIndex: index)];
}

void main() {
  group('model', () {
    test('a page keeps its figures through encoding: kind, place, size, rotation, colour, fixed, parameters', () async {
      final figures = [
        FigureModel(kind: 'axes', position: const Offset(10, 20), width: 80, height: 60, params: {'xMin': -2.5, 'grid': false, 'xStep': 1}),
        FigureModel(kind: 'smith', position: const Offset(12, 12), width: 186, height: 186, rotation: 0.25, color: Colors.blue,
            fixed: true, params: {'inverted': true}),
      ];
      final page = PageModel(pageWidth: 210, pageHeight: 297, figures: figures);
      final decoded = PageModel.decodeWithoutImages((await page.encode()).bytes).page;
      expect(decoded.figures, hasLength(2));
      for (var i = 0; i < 2; i++) {
        final (a, b) = (figures[i], decoded.figures[i]);
        expect((b.figureID, b.kind, b.position, b.width, b.height, b.rotation, b.color.toARGB32(), b.fixed),
            (a.figureID, a.kind, a.position, a.width, a.height, a.rotation, a.color.toARGB32(), a.fixed));
        expect(b.params, equals(a.params));
      }
    });

    test('pages stored before figures existed decode without figures, with their text boxes', () async {
      final bytes = (await PageModel(pageWidth: 210, pageHeight: 297).encode()).bytes;
      final old = Uint8List.sublistView(bytes, 0, bytes.length - 4);     //without the figure count
      final decoded = PageModel.decodeWithoutImages(old).page;
      expect(decoded.figures, isEmpty);
      expect(decoded.texts, isEmpty);
    });

    test('a figure of an unknown kind (a newer app) is kept and draws nothing', () async {
      final figure = FigureModel(kind: 'functionPlot', position: Offset.zero, width: 50, height: 40, params: {'f': 'sin(x)'});
      final decoded = PageModel.decodeWithoutImages((await PageModel(figures: [figure]).encode()).bytes).page.figures.single;
      expect(decoded.kind, 'functionPlot');
      expect(decoded.params, {'f': 'sin(x)'});
      expect(decoded.drawing.lines, isEmpty);
    });

    test('every kind draws inside its box, with its defaults and with the labels off', () {
      for (final kind in FigureKinds.all) {
        for (final labels in [true, false]) {
          for (final size in const [Size(80, 60), Size(186, 186), Size(20, 12)]) {
            final drawing = kind.draw(size, {...kind.defaultParams, 'labels': labels});
            if (size.width >= 80) expect(drawing.lines, isNotEmpty, reason: kind.id);
            final box = (Offset.zero & size).inflate(0.01);
            for (final line in drawing.lines) {
              for (final point in line.points) {
                expect(point.dx.isFinite && point.dy.isFinite, isTrue, reason: kind.id);
                expect(box.contains(point), isTrue, reason: '${kind.id} $size: $point');
              }
            }
          }
        }
      }
    });

    test('silly parameters draw nothing broken', () {
      for (final kind in FigureKinds.all) {
        final params = {
          for (final param in kind.params)
            param.key: param.type == FigureParamType.toggle ? true : (param.key.contains('Max') || param.key == 'max' ? -1.0 : 0),
        };
        final drawing = kind.draw(const Size(80, 60), params);
        for (final line in drawing.lines) {
          for (final point in line.points) {
            expect(point.dx.isFinite && point.dy.isFinite, isTrue, reason: kind.id);
          }
        }
      }
    });

    test('Smith chart: the r = 1 circle passes through the centre and touches the rim; inverted turned by 180°', () {
      const size = Size(100, 100);
      const center = Offset(50, 50);
      const radius = 49.5;
      bool near(Offset a, Offset b) => (a - b).distance < 0.3;
      for (final inverted in [false, true]) {
        final drawing = const SmithChartFigure().draw(size, {'labels': false, 'rings': false, 'scales': false, 'inverted': inverted});
        final touchPoint = center + Offset(inverted ? -radius : radius, 0);      //Γ = 1: where all circles meet
        final rOne = drawing.lines.where((l) => l.points.length > 2 && l.points.any((p) => near(p, center)));
        expect(rOne, isNotEmpty, reason: 'inverted: $inverted');
        expect(rOne.any((l) => l.points.any((p) => near(p, touchPoint))), isTrue);
        for (final line in drawing.lines) {
          for (final point in line.points) {
            expect((point - center).distance, lessThanOrEqualTo(radius + 1e-6));
          }
        }
      }
    });

    test('Smith chart: finer lines where there is room, ending on longer lines', () {
      final small = const SmithChartFigure().draw(const Size(100, 100), {'labels': false, 'rings': false, 'scales': false});
      final large = const SmithChartFigure().draw(const Size(186, 186), {'labels': false, 'rings': false, 'scales': false});
      expect(large.lines.length, greaterThan(small.lines.length));
      // rings and scales: more lines, still inside the box
      final page = const SmithChartFigure().draw(const Size(186, 273), {'labels': true});
      expect(page.lines.length, greaterThan(large.lines.length + 500));
      expect(page.labels.length, greaterThan(200));
    });

    test('Smith chart on a page: as wide as the page, the scales grow into the height left', () {
      const size = Size(200, 287);      //A4 with 5 mm margins
      final drawing = const SmithChartFigure().draw(size, {'labels': false});
      final points = [for (final l in drawing.lines) ...l.points];
      final left = points.map((p) => p.dx).reduce(math.min), right = points.map((p) => p.dx).reduce(math.max);
      final top = points.map((p) => p.dy).reduce(math.min), bottom = points.map((p) => p.dy).reduce(math.max);
      expect(right - left, greaterThan(198));
      expect(bottom - top, greaterThan(250), reason: 'chart and enlarged scales');
      expect(bottom, lessThanOrEqualTo(size.height));
    });

    test('number formats', () {
      expect([for (final v in [0.0, 2.0, -0.5, 1.25, 1e-15, 100.0]) formatFigureNumber(v)], ['0', '2', '-0.5', '1.25', '0', '100']);
      expect([for (final e in [-3, -1, 0, 1, 2, 3, 4, 6]) formatPowerOfTen(e)], ['1m', '100m', '1', '10', '100', '1k', '10k', '1M']);
    });

    test('the diagram tool keeps its choice and defaults in the settings', () {
      final template = DiagramTemplate.byID('semilog')!;
      final tool = DiagramTool(template: 'bode').withDefaults(template, {'xDecades': 5});
      final restored = DiagramTool.fromJson(tool.toJson());
      expect(restored.template, 'bode');
      expect(restored.paramsFor(template)['xDecades'], 5);
      expect(restored.paramsFor(DiagramTemplate.byID('semilogPage')!)['xDecades'], 4, reason: 'the page template has its own preset');
      expect(restored.withoutDefaults(template).paramsFor(template)['xDecades'], 3);
      expect(DiagramTool.fromJson({'type': 'DiagramTool', 'template': 'gone'}).template, 'axes');
      expect(DiagramTemplate.byID('smithInverted')!.figureKind.id, 'smith');
      expect(DiagramTool().paramsFor(DiagramTemplate.byID('smithInverted')!)['inverted'], isTrue);
    });

    test('toolbars saved before the diagram tool get it once, before the laser', () {
      final saved = [PenTool(), EraserTool(), LaserTool()];
      expect(EditorSetupNotifier.withDiagramTool(saved, offered: false).map((t) => t.type), ['PenTool', 'EraserTool', 'DiagramTool', 'LaserTool']);
      expect(EditorSetupNotifier.withDiagramTool(saved, offered: true), same(saved), reason: 'removed by the user');
    });
  });

  group('diagram tool', () {
    late Directory dir;
    late ProviderContainer container;
    late int docID;
    late PageModel page;
    late Offset origin;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('diagram_tool_test');
      container = ProviderContainer(overrides: [
        platformProvider.overrideWith(() => PlatformSettingsNotifier(dir.path, dir.path)),
        settingsProvider.overrideWith(_TestSettings.new),
        editorSetupProvider.overrideWith(_TestEditorSetup.new),
      ]);
      container.read(meshRendererEnabledProvider.notifier).set(false); //no Rust library in tests
    });

    tearDown(() async {
      container.dispose();
      await dir.delete(recursive: true);
    });

    List<FigureModel> figures([int? pageID]) => container.read(documentProvider(docID)).loadedPage(pageID ?? page.pageID)!.figures;
    void select(int tool) => (container.read(editorSetupProvider.notifier) as _TestEditorSetup).select(tool);

    Future<void> settle(WidgetTester tester) async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }

    Future<PageWidgetState> showPage(WidgetTester tester, [List<FigureModel> figures = const []]) async {
      page = PageModel(pageWidth: 210, pageHeight: 297, figures: figures);
      final path = p.join(dir.path, 'doc.bnf');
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
      origin = tester.getTopLeft(find.descendant(of: find.byType(PageWidget), matching: find.byType(Stack)).first);
      return tester.state<PageWidgetState>(find.byType(PageWidget));
    }

    Future<void> tap(WidgetTester tester, Offset at, {PointerDeviceKind kind = PointerDeviceKind.stylus}) async {
      final gesture = await tester.startGesture(origin + at, kind: kind);
      await gesture.up();
      await settle(tester);
    }

    Future<void> drag(WidgetTester tester, Offset from, Offset to) async {
      final gesture = await tester.startGesture(origin + from, kind: PointerDeviceKind.stylus);
      await tester.pump();
      for (var i = 1; i <= 10; i++) {
        await gesture.moveTo(origin + Offset.lerp(from, to, i / 10)!);
      }
      await gesture.up();
      await settle(tester);
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => container.read(openDocumentsProvider.notifier).close(docID));
    }

    testWidgets('a tap places the chosen diagram centred there, with the tool defaults; one undo step', (tester) async {
      await showPage(tester);
      final template = DiagramTemplate.byID('axes')!;
      final tool = (container.read(editorSetupProvider)[0].tools[0] as DiagramTool).withDefaults(template, {'xMax': 8.0});
      container.read(editorSetupProvider.notifier).state = [container.read(editorSetupProvider)[0].copyWith(tools: [tool, ...container.read(editorSetupProvider)[0].tools.skip(1)])];
      await tap(tester, const Offset(100, 100), kind: PointerDeviceKind.touch);
      final figure = figures().single;
      expect(figure.kind, 'axes');
      expect(figure.bounds.center, const Offset(100, 100));
      expect(figure.size, template.size);
      expect(figure.params['xMax'], 8.0);
      expect(figure.params['yMax'], 4.0, reason: "the kind's default");
      expect(figure.color, FigureModel.defaultColor);

      // near the edge: the whole diagram stays on the page
      await tap(tester, const Offset(205, 290));
      expect(figures(), hasLength(2));
      expect(figures().last.bounds.bottomRight, const Offset(210, 297));

      final notifier = container.read(documentProvider(docID).notifier);
      await tester.runAsync(notifier.undo);
      await tester.runAsync(notifier.undo);
      expect(figures(), isEmpty);
      await tester.runAsync(notifier.redo);
      expect(figures().single.figureID, figure.figureID);
      await close(tester);
    });

    testWidgets('the eraser leaves diagrams alone', (tester) async {
      final figure = FigureModel(kind: 'axes', position: const Offset(40, 40), width: 80, height: 60);
      await showPage(tester, [figure]);
      select(1);
      await tester.pump();
      await drag(tester, const Offset(30, 70), const Offset(130, 70));
      expect(figures().single.figureID, figure.figureID);
      await close(tester);
    });

    testWidgets('a tap on a diagram selects it: scale with a handle, recolour, delete', (tester) async {
      final figure = FigureModel(kind: 'axes', position: const Offset(40, 40), width: 80, height: 60);
      final state = await showPage(tester, [figure]);
      await tap(tester, const Offset(80, 70));
      expect(state.selectionActive, isTrue);
      expect(state.activeFigures.single.figureID, figure.figureID);
      expect(figures(), hasLength(1), reason: 'still on the page while selected');

      // right side handle: wider, not higher (about the centre: 40 -> 60 mm from it)
      await drag(tester, const Offset(120, 70), const Offset(140, 70));
      expect(state.activeFigures.single.width, closeTo(120, 0.5));
      expect(state.activeFigures.single.height, 60);
      expect(state.activeFigures.single.position.dx, closeTo(20, 0.5));

      // move
      await drag(tester, const Offset(80, 80), const Offset(90, 100));
      expect(state.activeFigures.single.position.dy, closeTo(60, 1e-6));

      container.read(editorSetupProvider.notifier).state = [container.read(editorSetupProvider)[0].copyWith(colorIndex: 1)];
      state.colorSelection(state.ref);
      await tap(tester, const Offset(200, 280));      //ends the selection
      expect(state.selectionActive, isFalse);
      final changed = figures().single;
      expect(changed.figureID, figure.figureID);
      expect(changed.width, closeTo(120, 0.5));
      expect(changed.color.toARGB32(), container.read(editorSetupProvider)[0].colors[1].toARGB32());
      expect(figures(), hasLength(1), reason: 'the tap that ended the selection places nothing');

      await tap(tester, const Offset(80, 90));
      expect(state.selectionActive, isTrue);
      await tester.runAsync(state.deleteSelection);
      await settle(tester);
      expect(figures(), isEmpty);
      await tester.runAsync(container.read(documentProvider(docID).notifier).undo);
      expect(figures().single.figureID, figure.figureID);
      await close(tester);
    });

    testWidgets('the lasso selects diagrams like other elements; a fixed one only when encircled and stays put', (tester) async {
      final smith = FigureModel(kind: 'smith', position: const Offset(12, 12), width: 186, height: 186, fixed: true);
      final state = await showPage(tester, [smith]);
      select(2);
      await tester.pump();
      Future<void> lasso(List<Offset> points) async {
        final gesture = await tester.startGesture(origin + points.first, kind: PointerDeviceKind.stylus);
        for (final pos in points) {
          await gesture.moveTo(origin + pos);
        }
        await gesture.up();
        await tester.pump();
      }

      // touching only (selection mode "touch"): not selected
      await lasso(const [Offset(80, 80), Offset(120, 80), Offset(120, 120), Offset(80, 120), Offset(80, 81)]);
      expect(state.selectionActive, isFalse);

      await lasso(const [Offset(5, 5), Offset(205, 5), Offset(205, 205), Offset(5, 205), Offset(5, 6)]);
      expect(state.activeFigures.single.figureID, smith.figureID);
      // a drag inside doesn't move it
      await drag(tester, const Offset(100, 100), const Offset(130, 130));
      expect(state.activeFigures.single.position, smith.position);
      expect(state.selectionActive, isTrue);
      await tester.runAsync(state.deleteSelection);
      await settle(tester);
      expect(figures(), isEmpty, reason: 'removed, the page stays');
      expect(container.read(documentProvider(docID)).pageList, [page.pageID]);
      await close(tester);
    });

    testWidgets('a diagram with its own page: a new page after the current one, same size and colour, no pattern', (tester) async {
      await showPage(tester);
      final notifier = container.read(documentProvider(docID).notifier);
      final template = DiagramTemplate.byID('smithInverted')!;
      late int index;
      await tester.runAsync(() async {
        index = await notifier.insertFigurePage(page.pageID, (area) => FigureModel(kind: template.kind, position: area.topLeft,
            width: area.shortestSide, height: area.shortestSide, params: DiagramTool().paramsFor(template), fixed: true));
      });
      final doc = container.read(documentProvider(docID));
      expect(index, 1);
      final added = doc.loadedPage(doc.pageList[1])!;
      expect((added.pageWidth, added.pageHeight, added.pageColor), (page.pageWidth, page.pageHeight, page.pageColor));
      expect(added.backgroundStrokes, isEmpty);
      expect(added.figures.single.params['inverted'], isTrue);
      await tester.runAsync(notifier.undo);
      expect(container.read(documentProvider(docID)).pageList, [page.pageID]);
      await close(tester);
    });
  });
}
