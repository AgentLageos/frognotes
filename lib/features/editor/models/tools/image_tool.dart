import 'package:frognotes/features/editor/models/tools/tool.dart';

/// Image tool: a tap on the page asks for an image (gallery or camera) and places it centred on
/// the tap. Images can also be inserted from the editor's menu.
///
/// Works with stylus, finger and mouse alike: only taps act, so one-finger scrolling keeps working
/// ([finger] is not used).
class ImageTool extends Tool {
  ImageTool({super.finger, super.toolID});

  @override
  Map<String, dynamic> toJson() => {'type': type, 'finger': finger};

  factory ImageTool.fromJson(Map<String, dynamic> json) => ImageTool(finger: json['finger'] as bool?);

  @override
  String get type => 'ImageTool';
}
