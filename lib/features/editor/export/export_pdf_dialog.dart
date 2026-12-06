import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:frognotes/core/providers/global_providers.dart';
import 'package:frognotes/core/utils/file_export.dart';
import 'package:frognotes/l10n/app_localizations.dart';

import 'pdf_export.dart';

/// "Export as PDF" in the editor: asks for a folder, saves the document, exports it with a
/// progress dialog (cancel possible) into a temporary file and copies that into the folder (on
/// Android through the Storage Access Framework, like the file manager's export; an existing file
/// of the same name is never overwritten).
Future<void> exportDocumentAsPdf(BuildContext context, WidgetRef ref, int docID) async {
  final text = AppLocalizations.of(context)!;
  final messenger = ScaffoldMessenger.of(context);
  final target = await FilePicker.pickDirectory(dialogTitle: text.choose_destination);
  if (target == null || !context.mounted) return;

  final notifier = ref.read(documentProvider(docID).notifier);
  final path = ref.read(documentProvider(docID)).pathToFile;
  final name = '${p.basenameWithoutExtension(path).isEmpty ? 'note' : p.basenameWithoutExtension(path)}.pdf';
  final tempDir = await Directory((await getTemporaryDirectory()).path).createTemp('pdf_export');
  final tempFile = File(p.join(tempDir.path, name));
  try {
    if (!context.mounted) return;
    final exported = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ExportProgressDialog(
        run: (onProgress, cancelled) async {
          await notifier.save();
          // Nothing writes the file while it is read (saves requested meanwhile wait).
          await notifier.store.exclusive(() => exportNoteToPdf(
                notifier.store.repository,
                ref.read(documentProvider(docID)).pageList,
                tempFile.path,
                onProgress: onProgress,
                cancelled: cancelled,
              ));
        },
      ),
    );
    if (exported != true) return;
    final where = await exportEntities([tempFile], target);
    messenger.showSnackBar(SnackBar(content: Text(text.pdf_exported_to(where))));
  } catch (e, stack) {
    print('export_pdf_dialog: $e\n$stack');
    messenger.showSnackBar(SnackBar(content: Text(text.export_error(e.toString()))));
  } finally {
    unawaited(tempDir.delete(recursive: true).catchError((_) => tempDir));
  }
}

/// Runs the export and shows its progress. Pops true when done, false when cancelled or failed
/// (a failure is shown in a snack bar).
class _ExportProgressDialog extends StatefulWidget {
  const _ExportProgressDialog({required this.run});

  final Future<void> Function(void Function(int done, int total) onProgress, bool Function() cancelled) run;

  @override
  State<_ExportProgressDialog> createState() => _ExportProgressDialogState();
}

class _ExportProgressDialogState extends State<_ExportProgressDialog> {
  int _done = 0;
  int _total = 0;
  bool _cancelled = false;

  @override
  void initState() {
    super.initState();
    unawaited(_export());
  }

  Future<void> _export() async {
    Object? error;
    var ok = false;
    try {
      await widget.run((done, total) {
        if (mounted) {
          setState(() {
            _done = done;
            _total = total;
          });
        }
      }, () => _cancelled);
      ok = true;
    } on PdfExportCancelled {
      ok = false;
    } catch (e, stack) {
      print('export_pdf_dialog: $e\n$stack');
      error = e;
    }
    if (!mounted) return;
    if (error != null) {
      final text = AppLocalizations.of(context)!;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text.export_error(error.toString()))));
    }
    Navigator.of(context).pop(ok);
  }

  @override
  Widget build(BuildContext context) {
    final text = AppLocalizations.of(context)!;
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(text.export_pdf),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LinearProgressIndicator(value: _total == 0 ? null : _done / _total),
            const SizedBox(height: 12),
            Text(_total == 0 ? '' : text.exporting_pdf(_done, _total)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _cancelled ? null : () => setState(() => _cancelled = true),
            child: Text(text.cancel),
          ),
        ],
      ),
    );
  }
}
