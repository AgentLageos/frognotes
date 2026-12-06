import 'package:flutter/material.dart';

import '../page/page_model.dart';
import '../page/stroke.dart';
import 'command.dart';

/// What a page setup changes on a page: size, paper colour and background lines. The page's
/// content (strokes, images, text, PDF background) is not part of it.
@immutable
class PageSetup {
  const PageSetup({
    required this.width,
    required this.height,
    required this.color,
    required this.horizontalSpaces,
    required this.verticalSpaces,
    required this.backgroundStrokes,
  });

  factory PageSetup.of(PageModel page) => PageSetup(
        width: page.pageWidth,
        height: page.pageHeight,
        color: page.pageColor,
        horizontalSpaces: page.horizontalSpaces,
        verticalSpaces: page.verticalSpaces,
        backgroundStrokes: page.backgroundStrokes,
      );

  final double width;
  final double height;
  final Color color;
  final List<double> horizontalSpaces;
  final List<double> verticalSpaces;
  final List<Stroke> backgroundStrokes;

  /// [page] with this setup (its content stays).
  PageModel applyTo(PageModel page) => page.copyWith(
        pageWidth: width,
        pageHeight: height,
        pageColor: color,
        horizontalSpaces: horizontalSpaces,
        verticalSpaces: verticalSpaces,
        backgroundStrokes: backgroundStrokes,
      );
}

/// A page setup applied to one or more pages (page setup dialog): each page's setup before and
/// after, and the document's default page before and after (null: unchanged).
class PageSetupCommand extends Command {
  PageSetupCommand({
    required this.before,
    required this.after,
    this.defaultBefore,
    this.defaultAfter,
    super.commandID,
  });

  final Map<int, PageSetup> before;
  final Map<int, PageSetup> after;
  final PageModel? defaultBefore;
  final PageModel? defaultAfter;
}
