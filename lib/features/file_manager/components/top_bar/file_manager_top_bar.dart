import 'package:frognotes/features/file_manager/components/top_bar/folder_navigation.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frognotes/features/settings/settings.dart';
import 'package:frognotes/core/providers/global_providers.dart';
import 'package:frognotes/l10n/app_localizations.dart';


import 'package:frognotes/features/file_manager/components/buttons/create_new_file_button.dart';
import 'package:frognotes/features/file_manager/components/buttons/create_new_folder_button.dart';



class FileManagerTopBar extends ConsumerWidget implements PreferredSizeWidget {

  final void Function(Directory) onLoadDir;
  final VoidCallback? onCreateNewFolder;
  final VoidCallback onImportFiles;

  final height1 = 40.0;      //height of the upper container
  final height2 = 0.0;     //height of the middle container
  final height3 = 30.0;      //height of the lower container

  final dynamic currentDir;      //path currently in and displayed at top



  const FileManagerTopBar({super.key,
    required this.currentDir,
    required this.onLoadDir,
    this.onCreateNewFolder,
    required this.onImportFiles,


  });




  @override
  Widget build(BuildContext context, WidgetRef ref) {


    return Container(
      color : Theme.of(context).colorScheme.primary,
      //color : settings.primary,
      child: SafeArea(
        bottom: false,
        child: Column(
          mainAxisSize: MainAxisSize.min, // only as tall as needed
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 0),
              child: SizedBox(
                height: height1,



                child: Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: FolderNavigation(currentDir: currentDir as Directory, onLoadDir: onLoadDir),
                    ),

                      SizedBox(width: 8),

                      Expanded(
                        flex: 3,
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [

                                IconButton(
                                    icon: Icon(Icons.file_download_outlined),
                                    color: Theme.of(context).colorScheme.onPrimary,
                                    onPressed: () {
                                      onImportFiles();

                                    }
                                ),
                              NewFileButton(
                                size: MaterialTapTargetSize.shrinkWrap,
                                onLoadDir: onLoadDir,
                                currentDir: currentDir,
                              ),

                              SizedBox(width: 6),

                              NewFolderButton(
                                size: MaterialTapTargetSize.shrinkWrap,
                                onLoadDir: onLoadDir,
                                currentDir: currentDir,
                              ),
                            ],
                            ),
                          ),
                        ),
                      ),

                    SizedBox(width: 6),

                    Builder(builder: (context) {
                      final grid = ref.watch(settingsProvider.select((s) => s.fileManagerGrid));
                      final text = AppLocalizations.of(context)!;
                      return IconButton(
                        icon: Icon(grid ? Icons.view_list : Icons.grid_view),
                        tooltip: grid ? text.list_view : text.grid_view,
                        color: Theme.of(context).colorScheme.onPrimary,
                        onPressed: () => ref.read(settingsProvider.notifier).setFileManagerGrid(!grid),
                      );
                    }),

                    IconButton(
                      icon: const Icon(Icons.settings),
                      color: Theme.of(context).colorScheme.onPrimary,
                      onPressed: () async {
                        await Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsPage()));
                        onLoadDir(currentDir);      //a restore from the backup (P6-07) may have added notes
                      },
                    ),
                  ],
                )
              ),
            ),

          ],
        ),
      ),
    );
  }







  @override
  Size get preferredSize => Size.fromHeight(height1+height2+height3);
}
