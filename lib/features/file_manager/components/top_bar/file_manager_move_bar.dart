import 'package:frognotes/features/file_manager/components/top_bar/folder_navigation.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import '../../../../../l10n/app_localizations.dart';


class FileManagerMoveBar extends StatelessWidget implements PreferredSizeWidget {

  final dynamic currentDir;
  final void Function(Directory) onLoadDir;
  final VoidCallback onCancelSelection;
  final VoidCallback onMoveEntities;



  final height1 = 40.0;      //height of the upper container




  const FileManagerMoveBar({super.key,
    required this.currentDir,
    required this.onLoadDir,
    required this.onMoveEntities,
    required this.onCancelSelection,


    //this.onCreateNewFolder,


  });




  @override
  Widget build(BuildContext context) {
    final text = AppLocalizations.of(context)!;
    return Container(
      color: Colors.blue,
      child: SafeArea(
        bottom: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 0),
              child: SizedBox(

                height: height1,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.start,
                  children: [

                    Expanded(
                      child: FolderNavigation(currentDir: currentDir as Directory, onLoadDir: onLoadDir,
                          color: Theme.of(context).colorScheme.onPrimary),
                    ),

                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(0, 30),

                      ),
                      onPressed: onMoveEntities,
                      child: Text(text.move, style: TextStyle(fontSize: 10)),
                    ),

                    SizedBox(width: 10),

                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(0, 30),

                      ),
                      onPressed: onCancelSelection,
                      child: Text(text.cancel, style: TextStyle(fontSize: 10)),
                    ),

                    SizedBox(width: 20),

                  ],

                ),
              ),
            ),
          ],
        ),
      ),
    );
  }







  @override
  Size get preferredSize => Size.fromHeight(height1);
}
