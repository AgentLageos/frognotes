import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../../l10n/app_localizations.dart';
import '../editor/data/document_file.dart';
import '../editor/models/page/document_model.dart';
import '../editor/models/page/image_model.dart';
import '../editor/models/page/page_model.dart';
import '../editor/models/page/text_box_model.dart';

/// The tutorial note: a document made in code on the first start, opened in the first tab. It
/// explains how to create documents and the basics of the app. Made in code (text boxes and the
/// app's own icons), so it is in the user's language and follows changes to the app.
///
/// It is made once ([shouldCreateTutorial]): deleting it doesn't bring it back, and it is not made
/// when there are notes already or a backup folder is set (a reinstall that will be restored).

/// SharedPreferences key: set once the first start has decided about the tutorial.
const tutorialPrefKey = 'tutorialDone';

/// SharedPreferences key of the backup folder (`BackupNotifier`).
const _backupFolderPrefKey = 'backupFolder';

/// True on the first start of the app with an empty [notesFolder] and no backup folder. Marks the
/// decision as made, so it is true only once.
Future<bool> shouldCreateTutorial(SharedPreferences prefs, String notesFolder) async {
  if (prefs.getBool(tutorialPrefKey) ?? false) return false;
  await prefs.setBool(tutorialPrefKey, true);
  if (prefs.getString(_backupFolderPrefKey) != null) return false;
  final dir = Directory(notesFolder);
  if (!await dir.exists()) return true;
  await for (final entity in dir.list()) {
    if (!p.basename(entity.path).startsWith('.')) return false;
  }
  return true;
}

/// True if the tutorial is to be made at this start (set in `main`).
final createTutorialProvider = Provider<bool>((ref) => false);

/// Returns the path of the tutorial note in [folder], creating it unless a file of that name is
/// there already. [defaultPage]: the page added when the user adds pages to it.
Future<String> createTutorialFile(String folder, AppLocalizations text, ColorScheme scheme, PageModel defaultPage) async {
  final path = p.join(folder, '${text.tutorial_file_name}.bnf');
  if (await File(path).exists()) return path;
  await Directory(folder).create(recursive: true);
  final doc = await buildTutorial(text, scheme, defaultPage);
  await (await createDocumentFile(path, doc)).close();
  return path;
}

/// The tutorial document.
Future<DocumentModel> buildTutorial(AppLocalizations text, ColorScheme scheme, PageModel defaultPage) async {
  final pages = [await _welcomePage(text, scheme)];
  return DocumentModel(
    pages: pages,
    defaultPage: defaultPage,
    created: DateTime.now(),
    author: 'FrogNotes',
    title: text.tutorial_file_name,
    pageList: [for (final page in pages) page.pageID],
    pageHeights: [for (final page in pages) page.pageHeight],
    pageWidths: [for (final page in pages) page.pageWidth],
  );
}

/// Page 1: welcome, creating documents, tabs, backup.
Future<PageModel> _welcomePage(AppLocalizations text, ColorScheme scheme) async {
  final page = _PageWriter(scheme);
  page.title(text.tutorial_title);
  page.paragraph(text.tutorial_intro);

  page.heading(text.tutorial_documents_heading);
  await page.iconRow(Icons.arrow_back, text.tutorial_back);
  await page.iconRow(Icons.note_add_outlined, text.tutorial_new_document);
  await page.iconRow(Icons.create_new_folder_outlined, text.tutorial_new_folder);
  await page.iconRow(Icons.file_download_outlined, text.tutorial_import);
  page.paragraph(text.tutorial_select);

  page.heading(text.tutorial_tabs_heading);
  await page.iconRow(Icons.add, text.tutorial_tabs);

  page.heading(text.tutorial_backup_heading);
  await page.iconRow(Icons.settings, text.tutorial_backup);

  return page.build();
}

/// Lays out a page from top to bottom: text boxes, and icons drawn like the app's top bar.
class _PageWriter {
  _PageWriter(this.scheme);

  final ColorScheme scheme;

  static const double width = 210, height = 297;
  static const double margin = 20;
  static const double contentWidth = width - 2 * margin;

  /// Size of an icon (mm) and the space between it and its text.
  static const double iconSize = 9, iconGap = 4;

  static const Color textColor = Color(0xFF222222);
  static final double titleSize = TextBoxModel.pointsToMm(26);
  static final double headingSize = TextBoxModel.pointsToMm(16);
  static final double bodySize = TextBoxModel.pointsToMm(12);

  final texts = <TextBoxModel>[];
  final images = <ImageModel>[];

  /// Top of the next element (mm).
  double y = margin;

  /// Adds a text box at [x] and returns its height.
  double _text(String value, double x, double boxWidth, double fontSize, Color color) {
    final box = TextBoxModel(position: Offset(x, y), width: boxWidth, text: value, fontSize: fontSize, color: color);
    texts.add(box);
    return box.size.height;
  }

  void title(String value) => y += _text(value, margin, contentWidth, titleSize, scheme.primary) + 6;

  void heading(String value) {
    y += 4;
    y += _text(value, margin, contentWidth, headingSize, scheme.primary) + 3;
  }

  void paragraph(String value) => y += _text(value, margin, contentWidth, bodySize, textColor) + 4;

  /// An icon with text to its right; the icon is centred on the first line of the text.
  Future<void> iconRow(IconData icon, String value) async {
    final x = margin + iconSize + iconGap;
    final lineHeight = bodySize * TextBoxModel.lineHeight;
    final top = y + lineHeight / 2 - iconSize / 2;
    images.add(ImageModel(
      position: Offset(margin, top),
      width: iconSize,
      height: iconSize,
      rotation: 0,
      encodedBytes: await renderIcon(icon, scheme.primary, scheme.onPrimary),
    ));
    final textHeight = _text(value, x, contentWidth - iconSize - iconGap, bodySize, textColor);
    y = max(y + textHeight, top + iconSize) + 4;
  }

  PageModel build() => PageModel(pageWidth: width, pageHeight: height, pageColor: Colors.white, texts: texts, images: images);
}

/// [icon] in [foreground] on a rounded square of [background], as a PNG.
Future<Uint8List> renderIcon(IconData icon, Color background, Color foreground, {int size = 96}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final s = size.toDouble();
  canvas.drawRRect(
    RRect.fromRectAndRadius(Rect.fromLTWH(0, 0, s, s), Radius.circular(s * 0.22)),
    Paint()..color = background,
  );
  final glyph = TextPainter(
    text: TextSpan(
      text: String.fromCharCode(icon.codePoint),
      style: TextStyle(
        inherit: false,
        fontSize: s * 0.62,
        fontFamily: icon.fontFamily,
        package: icon.fontPackage,
        color: foreground,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  glyph.paint(canvas, Offset((s - glyph.width) / 2, (s - glyph.height) / 2));
  final image = await recorder.endRecording().toImage(size, size);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

/// Creates the tutorial in [notesFolder] if it isn't there, and opens it with [open]. Used on the
/// first start (see [createTutorialProvider]) and from the settings.
Future<void> createAndOpenTutorial({
  required AppLocalizations text,
  required ColorScheme scheme,
  required String notesFolder,
  required PageModel defaultPage,
  required Future<void> Function(String path) open,
}) async {
  try {
    await open(await createTutorialFile(notesFolder, text, scheme, defaultPage));
  } catch (e) {
    print('tutorial: opening the tutorial failed: $e');
  }
}
