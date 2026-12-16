import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:frognotes/features/editor/components/top_bar/editor_top_bar_panel.dart';
import 'package:frognotes/features/settings/components/toolbar_customize_page.dart';
import '../../../core/providers/global_providers.dart';
import '../../../l10n/app_localizations.dart';
import '../models/settings.dart';
import '../../../core/components/top_bar_zoom.dart';

class EditorSettings extends ConsumerWidget {
  const EditorSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final language = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final topBarScale = ref.watch(settingsProvider.select((s) => s.topBarScale));
    final autoSave = ref.watch(settingsProvider.select((s) => s.autoSave));

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(language.editor, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
        const SizedBox(height: 20),

        // Preview of the toolbar (scrolls and selects like in the editor); its layout
        // is edited on its own page.
        Container(
          decoration: BoxDecoration(
            border: Border.all(color: scheme.primary.withValues(alpha: 0.5), width: 2),
            borderRadius: BorderRadius.circular(8),
          ),
          child: const Padding(
            padding: EdgeInsets.all(8.0),
            child: TopBarZoom(child: EditorTopBarPanel()),
          ),
        ),
        const SizedBox(height: 8),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(language.top_bar_size),
          subtitle: Text(language.top_bar_size_hint),
          trailing: Text('${(topBarScale * 100).round()} %'),
        ),
        Slider(
          value: topBarScale,
          min: minTopBarScale,
          max: maxTopBarScale,
          divisions: ((maxTopBarScale - minTopBarScale) * 10).round(),
          label: '${(topBarScale * 100).round()} %',
          // the bars and the preview above follow while dragging; saved when released
          onChanged: (v) => ref.read(settingsProvider.notifier).setTopBarScale(v, persist: false),
          onChangeEnd: (v) => ref.read(settingsProvider.notifier).setTopBarScale(v),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.tune),
          title: Text(language.toolbar_customize),
          trailing: const Icon(Icons.arrow_forward_ios),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const ToolbarCustomizePage()),
          ),
        ),
        const SizedBox(height: 12),

        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(language.auto_save),
          subtitle: Text(language.auto_save_hint),
          value: autoSave,
          onChanged: (value) => ref.read(settingsProvider.notifier).setAutoSave(value),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          enabled: autoSave,
          title: Text(language.auto_save_interval),
          trailing: DropdownButton<int>(
            value: ref.watch(settingsProvider.select((s) => s.autoSaveSeconds)),
            items: [
              for (final s in Settings.autoSaveChoices)
                DropdownMenuItem(value: s, child: Text(s < 60 ? language.seconds_short(s) : language.minutes_short(s ~/ 60))),
            ],
            onChanged: autoSave
                ? (value) {
                    if (value != null) ref.read(settingsProvider.notifier).setAutoSaveSeconds(value);
                  }
                : null,
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(language.selection_highlight),
          subtitle: Text(language.selection_highlight_hint),
          value: ref.watch(settingsProvider.select((s) => s.selectionHighlight)),
          onChanged: (value) => ref.read(settingsProvider.notifier).setSelectionHighlight(value),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(language.undo_steps),
          subtitle: Text(language.undo_steps_hint),
          trailing: DropdownButton<int>(
            value: ref.watch(settingsProvider.select((s) => s.undoSteps)),
            items: [
              for (final n in Settings.undoStepsChoices) DropdownMenuItem(value: n, child: Text('$n')),
            ],
            onChanged: (value) {
              if (value != null) ref.read(settingsProvider.notifier).setUndoSteps(value);
            },
          ),
        ),
      ],
    );
  }
}
