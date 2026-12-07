import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../core/bnf/bnf_repository.dart';
import '../editor/data/document_file.dart';
import '../editor/models/page/document_model.dart';
import '../editor/models/page/page_model.dart';
import 'formats/goodnotes_importer.dart';
import 'formats/onenote_importer.dart';
import 'formats/write_importer.dart';

/// Import of notes from other apps' file formats.
///
/// Each format has its own translator in `formats/` implementing [NoteFormatImporter]: it turns
/// the file's bytes into an [ImportedNote] (frognotes pages and the PDFs they use as
/// backgrounds) and knows nothing about `.bnf` files. [importNote] picks the translator by file
/// extension and writes the result as a new note. A new format is one new file in `formats/`
/// plus an entry in [noteImporters].

/// All formats that can be imported.
const List<NoteFormatImporter> noteImporters = [
  GoodnotesImporter(),
  WriteImporter(),
  OnenoteImporter(),
];

/// The importer for the file at [path] (by extension), or null if no format matches.
NoteFormatImporter? noteImporterFor(String path) {
  final extension = p.extension(path).toLowerCase();
  for (final importer in noteImporters) {
    if (importer.extensions.contains(extension)) return importer;
  }
  return null;
}

/// Translates one foreign note format into frognotes pages.
///
/// Implementations are stateless (const) and pure: [convert] gets the whole file and runs in a
/// background isolate, so it must not use Flutter bindings, plugins or the file system. Formats
/// read by the Rust library override [importFile] instead.
abstract class NoteFormatImporter {
  const NoteFormatImporter();

  /// Name of the format for messages, e.g. "GoodNotes".
  String get formatName;

  /// File extensions of the format, lower case with the dot (".goodnotes").
  List<String> get extensions;

  /// Converts the file [bytes] into a note titled [title]. Throws a [NoteImportException] if
  /// the bytes are not a readable file of this format. Content that can't be converted is left
  /// out and counted in [ImportedNote.skipped] instead of failing the import.
  ImportedNote convert(Uint8List bytes, {required String title});

  /// Reads the file at [path] as a note titled [title]: by default its bytes through [convert]
  /// in a background isolate.
  Future<ImportedNote> importFile(String path, {required String title}) async {
    final bytes = await File(path).readAsBytes();
    return Isolate.run(() => convert(bytes, title: title), debugName: 'importNote');
  }
}

/// A file that couldn't be read as its format.
class NoteImportException implements Exception {
  NoteImportException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The result of [NoteFormatImporter.convert].
class ImportedNote {
  ImportedNote({required this.title, required this.pages, this.pdfs = const {}, this.skipped = const {}});

  final String title;

  /// The pages in document order. Their [PageModel.pdfBackground]s refer to [pdfs].
  final List<PageModel> pages;

  /// PDF files by block ID, for the pages' PDF backgrounds.
  final Map<int, Uint8List> pdfs;

  /// Elements left out, by kind ("text", "shape", ...), for the user and the log.
  final Map<String, int> skipped;

  int get skippedCount => skipped.values.fold(0, (a, b) => a + b);
}

/// Result of [importNote]: the new note and what was left out.
typedef NoteImportResult = ({String notePath, int pageCount, Map<String, int> skipped});

/// Imports the file at [path] with its format's [NoteFormatImporter] into a new note next to it
/// ([freeNotePath]), written under a temporary name and renamed when complete. Throws a
/// [NoteImportException] for unsupported or unreadable files.
Future<NoteImportResult> importNote(String path, {PageModel? defaultPage}) async {
  final importer = noteImporterFor(path);
  if (importer == null) throw NoteImportException('Unsupported file type: ${p.extension(path)}');
  final title = p.basenameWithoutExtension(path);
  final note = await importer.importFile(path, title: title);
  print('note_import: $path (${importer.formatName}): ${note.pages.length} pages, ${note.pdfs.length} PDFs'
      '${note.skipped.isEmpty ? '' : ', skipped ${note.skipped}'}');
  final notePath = await freeNotePath(path);
  await writeImportedNote(note, notePath, defaultPage: defaultPage);
  return (notePath: notePath, pageCount: note.pages.length, skipped: note.skipped);
}

/// Writes [note] as a new `.bnf` file at [notePath]. The file appears only when complete.
Future<void> writeImportedNote(ImportedNote note, String notePath, {PageModel? defaultPage}) async {
  final pages = note.pages;
  final document = DocumentModel(
    pages: const [],
    defaultPage: defaultPage,
    author: '',
    title: note.title,
    created: DateTime.now(),
    pageList: [for (final page in pages) page.pageID],
    pageHeights: [for (final page in pages) page.pageHeight],
    pageWidths: [for (final page in pages) page.pageWidth],
  );

  final temp = '$notePath.import.tmp';
  // BnfRepository copies PDF blocks from files, so the PDFs go through temporary files.
  final pdfFiles = <int, String>{};
  try {
    for (final entry in note.pdfs.entries) {
      final file = '$temp.${entry.key}.pdf';
      await File(file).writeAsBytes(entry.value, flush: true);
      pdfFiles[entry.key] = file;
    }
    final repository = await BnfRepository.create(temp, metadata: document.toMetadata(), overwrite: true);
    try {
      final encoded = await encodePages(pages);
      await repository.write(pages: encoded.pages, images: encoded.images, pdfFiles: pdfFiles,
          metadata: document.toMetadata());
    } finally {
      await repository.close();
    }
    await File(temp).rename(notePath);
  } finally {
    for (final file in [...pdfFiles.values, temp]) {
      await _deleteIfExists(file);
    }
  }
}

/// Path for a note created from the file at [sourcePath]: same folder and name with a `.bnf`
/// extension, or `name (1).bnf`, `name (2).bnf`, ... if that exists, so nothing is overwritten.
Future<String> freeNotePath(String sourcePath) async {
  final dir = p.dirname(sourcePath);
  final name = p.basenameWithoutExtension(sourcePath);
  var candidate = p.join(dir, '$name.bnf');
  for (var i = 1; await FileSystemEntity.type(candidate) != FileSystemEntityType.notFound; i++) {
    candidate = p.join(dir, '$name ($i).bnf');
  }
  return candidate;
}

Future<void> _deleteIfExists(String path) async {
  try {
    await File(path).delete();
  } on FileSystemException {
    // already gone
  }
}
