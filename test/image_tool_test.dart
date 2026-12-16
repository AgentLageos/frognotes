import 'package:flutter_test/flutter_test.dart';
import 'package:frognotes/features/editor/models/tools/eraser_tool.dart';
import 'package:frognotes/features/editor/models/tools/image_tool.dart';
import 'package:frognotes/features/editor/models/tools/laser_tool.dart';
import 'package:frognotes/features/editor/models/tools/pen_tool.dart';
import 'package:frognotes/features/editor/models/tools/text_tool.dart';
import 'package:frognotes/features/editor/providers/editor_setup_notifier.dart';

void main() {
  test('the image tool is saved and loaded', () {
    final json = ImageTool().toJson();
    expect(json['type'], 'ImageTool');
    expect(ImageTool.fromJson(json), isA<ImageTool>());
  });

  test('toolbars saved before the image tool get it once, after the text tool', () {
    final withText = [PenTool(), TextTool(), LaserTool()];
    expect(EditorSetupNotifier.withImageTool(withText, offered: false).map((t) => t.type),
        ['PenTool', 'TextTool', 'ImageTool', 'LaserTool']);
    final noText = [PenTool(), EraserTool(), LaserTool()];
    expect(EditorSetupNotifier.withImageTool(noText, offered: false).map((t) => t.type),
        ['PenTool', 'EraserTool', 'ImageTool', 'LaserTool']);
    expect(EditorSetupNotifier.withImageTool(withText, offered: true), same(withText), reason: 'removed by the user');
  });
}
