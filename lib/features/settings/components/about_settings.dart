import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;

import '../../../core/providers/global_providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../file_manager/components/buttons/create_new_file_button.dart' show editorIndex;
import '../../tabs/tabs_notifier.dart';
import '../../tutorial/tutorial.dart';

class AboutSettings extends ConsumerStatefulWidget {
  const AboutSettings({super.key});

  @override
  ConsumerState<AboutSettings> createState() => _AboutSettingsState();
}

class _AboutSettingsState extends ConsumerState<AboutSettings> {
  String version = "";
  String buildNumber = "";

  late final language = AppLocalizations.of(context)!;

  @override
  void initState() {
    super.initState();
    _loadVersion();
  }
  Future<void> _loadVersion() async {
    final info = await PackageInfo.fromPlatform();
    setState((){
      version = info.version;
      buildNumber = info.buildNumber;
    });
  }


  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(language.about, style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
        SizedBox(height: 20),
        ListTile(title: Text(language.app_version), subtitle: Text(version)),
        ListTile(title: Text(language.build_number), subtitle: Text(buildNumber)),
        ListTile(title: Text(language.developed_by), subtitle: Text("Lageos")),
        const Divider(),
        ListTile(
          title: Text(language.show_tutorial),
          subtitle: Text(language.show_tutorial_hint),
          trailing: const Icon(Icons.chevron_right),
          onTap: _showTutorial,
        ),
        ListTile(
          title: Text(language.open_source_licenses),
          subtitle: Text(language.view_licenses_of_used_libraries),
          trailing: const Icon(Icons.chevron_right),
          onTap: () {
            showLicensePage(
              context: context,
              applicationName: "FrogNotes",
              applicationVersion: version,
              applicationLegalese: "© 2026 Lageos",
            );
          },
        ),
      ],
    );
  }

  /// Opens the tutorial note (made again in the notes folder if it was deleted) in the tab the
  /// settings were opened from.
  void _showTutorial() {
    final text = language;
    final scheme = Theme.of(context).colorScheme;
    final tabs = ref.read(tabsProvider.notifier);
    final tabID = ref.read(tabsProvider).activeID;
    final notesFolder = p.join(ref.read(platformProvider).homeDirectory, 'frognotes');
    final defaultPage = ref.read(editorSetupProvider)[editorIndex].defaultPage;
    Navigator.of(context).popUntil((route) => route.isFirst);
    createAndOpenTutorial(
      text: text,
      scheme: scheme,
      notesFolder: notesFolder,
      defaultPage: defaultPage,
      open: (path) => tabs.openDocument(tabID, path),
    );
  }
}
