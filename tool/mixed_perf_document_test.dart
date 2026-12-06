// Generates a .bnf document that mixes handwritten pages (3000 strokes each by default) with typed
// text pages, for performance tests on the device.
//
// Not part of the normal test run (lives in tool/). Run with:
//   flutter test tool/mixed_perf_document_test.dart
// Environment variables (all optional):
//   BN_OUT           output path                  (default: build/perf_mixed.bnf)
//   BN_STROKE_PAGES  number of handwritten pages  (default: 6)
//   BN_TEXT_PAGES    number of typed pages        (default: 6)
//   BN_STROKES       strokes per handwritten page (default: 3000)
//   BN_BOXES         text boxes per typed page    (default: 24)
//   BN_WORDS         words per typed page         (default: 700)
//   BN_PT            font size in points          (default: 11)
//   BN_ORDER         'alternate' (stroke, text, stroke, ...) or 'blocks' (all stroke pages, then
//                    all text pages)              (default: alternate)
//
// The pages come from the two single-kind generators (generate_perf_document_test.dart and
// text_perf_test.dart), with the same seeds, so a handwritten page here equals the page of the same
// index there. Copy to the tablet with `adb push build/perf_mixed.bnf /sdcard/Download/`.
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frognotes/features/editor/data/document_file.dart';
import 'package:frognotes/features/editor/models/page/document_model.dart';
import 'package:frognotes/features/editor/models/page/page_model.dart';
import 'package:frognotes/features/editor/models/page/text_box_model.dart';

import 'generate_perf_document_test.dart' show handwriting, rectangle, pageW, pageH;
import 'text_perf_test.dart' show typedPage;

PageModel strokePage(int i, int perPage) {
  final strokes = handwriting(perPage, Random(1000 + i));
  if (i.isOdd) {
    strokes.addAll([for (int k = 0; k < 5; k++) rectangle(20 + k * 35, 250, 25, 15)]);
  }
  return PageModel(pageWidth: pageW, pageHeight: pageH, strokes: strokes)
      .withBackgroundSpacing([8], [], const Color(0xFFB0BEC5), 0.15);
}

PageModel textPage(int i, {required int boxes, required int words, required double fontSize}) =>
    PageModel(
      pageWidth: pageW,
      pageHeight: pageH,
      texts: typedPage(Random(2000 + i), boxes: boxes, words: words, fontSize: fontSize),
    ).withBackgroundSpacing([fontSize * TextBoxModel.lineHeight], [], const Color(0xFFB0BEC5), 0.15);

void main() {
  test('generate mixed (strokes + text) performance test document', () async {
    final env = Platform.environment;
    final out = env['BN_OUT'] ?? 'build/perf_mixed.bnf';
    final strokePages = int.parse(env['BN_STROKE_PAGES'] ?? '6');
    final textPages = int.parse(env['BN_TEXT_PAGES'] ?? '6');
    final perPage = int.parse(env['BN_STROKES'] ?? '3000');
    final boxes = int.parse(env['BN_BOXES'] ?? '24');
    final words = int.parse(env['BN_WORDS'] ?? '700');
    final fontSize = TextBoxModel.pointsToMm(double.parse(env['BN_PT'] ?? '11'));
    final order = env['BN_ORDER'] ?? 'alternate';
    if (order != 'alternate' && order != 'blocks') {
      fail("BN_ORDER must be 'alternate' or 'blocks', not '$order'");
    }

    final handwritten = [for (int i = 0; i < strokePages; i++) strokePage(i, perPage)];
    final typed = [
      for (int i = 0; i < textPages; i++) textPage(i, boxes: boxes, words: words, fontSize: fontSize),
    ];
    final pages = <PageModel>[];
    if (order == 'blocks') {
      pages
        ..addAll(handwritten)
        ..addAll(typed);
    } else {
      for (int i = 0; i < max(strokePages, textPages); i++) {
        if (i < strokePages) pages.add(handwritten[i]);
        if (i < textPages) pages.add(typed[i]);
      }
    }

    final doc = DocumentModel(
      pages: pages,
      created: DateTime(2026, 12, 6),
      author: 'generator',
      title: 'Mixed performance test',
      pageList: [for (final p in pages) p.pageID],
      pageHeights: [for (final p in pages) p.pageHeight],
    );
    final file = File(out);
    if (file.existsSync()) file.deleteSync();
    file.parent.createSync(recursive: true);
    await (await createDocumentFile(out, doc)).close();

    final strokes = handwritten.fold<int>(0, (a, p) => a + p.strokes.length);
    final points = handwritten.fold<int>(0, (a, p) => a + p.strokes.fold<int>(0, (b, s) => b + s.points.length));
    final textBoxes = typed.fold<int>(0, (a, p) => a + p.texts.length);
    final chars = typed.fold<int>(0, (a, p) => a + p.texts.fold<int>(0, (b, t) => b + t.text.length));
    print('wrote $out ($order): ${pages.length} pages, '
        '$strokePages handwritten ($strokes strokes, $points points), '
        '$textPages typed ($textBoxes text boxes, $chars characters), ${file.lengthSync()} bytes');
  });
}
