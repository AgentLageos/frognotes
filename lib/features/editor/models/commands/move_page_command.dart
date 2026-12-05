import 'command.dart';

/// Page [pageID] moved from [fromIndex] to [toIndex] (positions in the page list before and
/// after the move). Undo moves it back; the page content doesn't change.
class MovePageCommand extends Command {
  final int pageID;
  final int fromIndex;
  final int toIndex;

  MovePageCommand({
    required this.pageID,
    required this.fromIndex,
    required this.toIndex,
    super.commandID,
  });
}
