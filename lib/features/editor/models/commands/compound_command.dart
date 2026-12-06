import 'command.dart';

/// Several commands that are one undo step (e.g. a selection moved to another page: removed from
/// one page, added to the other). Undo undoes them in reverse order, redo in order.
class CompoundCommand extends Command {
  CompoundCommand(this.commands, {super.commandID});

  final List<Command> commands;
}
