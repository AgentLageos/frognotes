import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frognotes/core/bnf/bnf_repository.dart';
import 'package:frognotes/features/editor/data/document_file.dart';
import 'package:frognotes/features/editor/models/page/page_model.dart';
import 'package:frognotes/features/tutorial/tutorial.dart';
import 'package:frognotes/l10n/app_localizations.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// The tutorial note made on the first start (tutorial.dart).
void main() {
  late Directory notes;

  setUp(() async {
    notes = await Directory.systemTemp.createTemp('tutorial_test');
  });

  tearDown(() async {
    await notes.delete(recursive: true);
  });

  Future<SharedPreferences> prefs([Map<String, Object> values = const {}]) async {
    SharedPreferences.setMockInitialValues(values);
    return SharedPreferences.getInstance();
  }

  group('shouldCreateTutorial', () {
    test('true once on the first start with an empty notes folder', () async {
      final store = await prefs();
      expect(await shouldCreateTutorial(store, notes.path), isTrue);
      expect(await shouldCreateTutorial(store, notes.path), isFalse);
    });

    test('true when the notes folder does not exist yet', () async {
      expect(await shouldCreateTutorial(await prefs(), p.join(notes.path, 'missing')), isTrue);
    });

    test('hidden files do not count as notes', () async {
      await File(p.join(notes.path, '.nomedia')).writeAsString('');
      expect(await shouldCreateTutorial(await prefs(), notes.path), isTrue);
    });

    test('false when there are notes (an update of an existing install)', () async {
      await Directory(p.join(notes.path, 'Uni')).create();
      final store = await prefs();
      expect(await shouldCreateTutorial(store, notes.path), isFalse);
      // Decided for good: deleting the notes later doesn't bring the tutorial.
      await Directory(p.join(notes.path, 'Uni')).delete();
      expect(await shouldCreateTutorial(store, notes.path), isFalse);
    });

    test('false when a backup folder is set (to be restored)', () async {
      expect(await shouldCreateTutorial(await prefs({'backupFolder': '/backup'}), notes.path), isFalse);
    });
  });

  for (final locale in AppLocalizations.supportedLocales) {
    test('creates a readable note with text and icons ($locale)', () async {
      final text = lookupAppLocalizations(locale);
      final scheme = ColorScheme.fromSeed(seedColor: Colors.purple);
      final defaultPage = PageModel(pageWidth: 210, pageHeight: 297);

      final path = await createTutorialFile(notes.path, text, scheme, defaultPage);
      expect(path, p.join(notes.path, '${text.tutorial_file_name}.bnf'));
      // A second call returns the note there (never overwrites it).
      final modified = await File(path).lastModified();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(await createTutorialFile(notes.path, text, scheme, defaultPage), path);
      expect(await File(path).lastModified(), modified);

      final repo = await BnfRepository.open(path);
      try {
        expect(repo.metadata['title'], text.tutorial_file_name);
        final ids = (repo.metadata['pageList'] as List).cast<int>();
        expect(ids, isNotEmpty);
        final records = await repo.readPages(ids);
        final pages = await decodePages(repo, [for (final id in ids) records[id]!]);
        final first = pages.first;
        expect([for (final t in first.texts) t.text], containsAll([text.tutorial_title, text.tutorial_new_document]));
        expect(first.images, isNotEmpty);
        // Everything is on the page.
        final page = Offset.zero & Size(first.pageWidth, first.pageHeight);
        for (final t in first.texts) {
          expect(page.contains(t.bounds.bottomRight), isTrue, reason: t.text);
        }
        for (final image in first.images) {
          expect(page.contains(image.getBounds().bottomRight), isTrue);
        }
      } finally {
        await repo.close();
      }
    });
  }
}
