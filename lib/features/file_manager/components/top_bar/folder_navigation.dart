import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import 'package:frognotes/core/providers/global_providers.dart';

/// The left part of the file manager's bars: a labelled back button to the parent folder
/// ("‹ parent") and the current folder's name, or its whole path (setting "Show folder path").
///
/// With the path hidden, the notes folder is the top: no back button there (above it are only the
/// app's own folders). With the path shown, every folder up to the file system root is reachable.
class FolderNavigation extends ConsumerWidget {
  const FolderNavigation({super.key, required this.currentDir, required this.onLoadDir, this.color});

  final Directory currentDir;
  final void Function(Directory) onLoadDir;

  /// Text and icon color; the bar's onPrimary when null.
  final Color? color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final showPath = ref.watch(settingsProvider.select((s) => s.showFolderPath));
    final notesFolder = p.join(ref.watch(platformProvider).homeDirectory, 'frognotes');
    final color = this.color ?? Theme.of(context).colorScheme.onPrimary;

    final path = p.normalize(currentDir.path);
    final parent = currentDir.parent;
    final atTop = !folderHasBackButton(currentDir.path, notesFolder, showPath: showPath);

    return Row(
      children: [
        if (!atTop)
          Padding(
            padding: const EdgeInsets.only(left: 4, right: 8),
            child: TextButton.icon(
              onPressed: () => onLoadDir(parent),
              icon: Icon(Icons.arrow_back_ios_new, size: 18, color: color),
              label: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Text(
                  _name(parent.path),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: 15),
                ),
              ),
              style: TextButton.styleFrom(
                // a visible button: a light rounded background in the bar's text color
                backgroundColor: color.withValues(alpha: 0.12),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              ),
            ),
          )
        else
          const SizedBox(width: 16),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            reverse: showPath, // a long path shows its end (the current folder)
            child: Text(
              showPath ? currentDir.path : _name(path),
              maxLines: 1,
              style: TextStyle(
                color: color,
                fontSize: showPath ? 14 : 17,
                fontWeight: showPath ? FontWeight.normal : FontWeight.w600,
              ),
            ),
          ),
        ),
      ],
    );
  }

  static String _name(String path) {
    final name = p.basename(path);
    return name.isEmpty ? path : name;
  }
}

/// Whether [FolderNavigation] shows a back button in folder [current]: not at the file system
/// root, and not at [notesFolder] while the path is hidden.
bool folderHasBackButton(String current, String notesFolder, {required bool showPath}) {
  final dir = Directory(current);
  return !(dir.parent.path == dir.path || !showPath && p.equals(p.normalize(current), notesFolder));
}
