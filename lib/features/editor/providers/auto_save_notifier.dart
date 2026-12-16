import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:frognotes/core/backup/backup_notifier.dart';
import 'package:frognotes/core/providers/global_providers.dart';

/// Saves the open documents that have unsaved changes every `autoSaveSeconds` (setting "Auto
/// save"); nothing is written for documents without changes.
///
/// A save encodes the changed pages on the UI thread, so it waits until nobody touches the screen
/// and the last touch is [quietTime] ago: it never runs while a stroke is drawn or the page is
/// dragged. Read once (by the app shell) to start it; it follows the settings.
class AutoSaveNotifier extends Notifier<void> {
  /// How long no pointer must have touched the screen before an auto save runs.
  static const quietTime = Duration(seconds: 2);

  Timer? _timer;
  Timer? _retry;
  final Set<int> _pointersDown = {};
  DateTime _lastInput = DateTime.fromMillisecondsSinceEpoch(0);
  bool _saving = false;

  @override
  void build() {
    final (enabled, seconds) = ref.watch(settingsProvider.select((s) => (s.autoSave, s.autoSaveSeconds)));
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    ref.onDispose(() {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
      _timer?.cancel();
      _retry?.cancel();
      _pointersDown.clear();
    });
    if (enabled) _timer = Timer.periodic(Duration(seconds: seconds), (_) => _due());
  }

  void _onPointer(PointerEvent event) {
    _lastInput = DateTime.now();
    if (event is PointerDownEvent) _pointersDown.add(event.pointer);
    if (event is PointerUpEvent || event is PointerCancelEvent) _pointersDown.remove(event.pointer);
  }

  /// The interval is over: save now, or once the screen has been quiet for [quietTime].
  void _due() {
    if (_retry != null) return;
    final quietFor = DateTime.now().difference(_lastInput);
    if (_pointersDown.isNotEmpty || quietFor < quietTime) {
      _retry = Timer(quietTime - (quietFor < quietTime ? quietFor : Duration.zero) + const Duration(milliseconds: 100), () {
        _retry = null;
        _due();
      });
      return;
    }
    unawaited(saveChanged());
  }

  /// Saves every open document with unsaved changes; backs up if one was saved. Returns how many
  /// were saved.
  Future<int> saveChanged() async {
    if (_saving) return 0;
    _saving = true;
    try {
      var saved = 0;
      final start = DateTime.now();
      for (final docID in [...ref.read(openDocumentsProvider)]) {
        final document = ref.read(documentProvider(docID).notifier);
        if (!document.hasUnsavedChanges) continue;
        await document.save();
        saved++;
      }
      if (saved > 0) {
        print('auto_save: saved $saved document(s) in ${DateTime.now().difference(start).inMilliseconds} ms');
        ref.read(backupProvider.notifier).backUpAfterSave();
      }
      return saved;
    } finally {
      _saving = false;
    }
  }
}

final autoSaveProvider = NotifierProvider<AutoSaveNotifier, void>(AutoSaveNotifier.new);
