import 'package:flutter_test/flutter_test.dart';
import 'package:frognotes/features/file_manager/components/top_bar/folder_navigation.dart';

void main() {
  const notes = '/data/app/frognotes';

  test('with the path hidden, the notes folder is the top', () {
    expect(folderHasBackButton(notes, notes, showPath: false), isFalse);
    expect(folderHasBackButton('$notes/', notes, showPath: false), isFalse);
    expect(folderHasBackButton('$notes/school', notes, showPath: false), isTrue);
  });

  test('with the path shown, everything up to the root is reachable', () {
    expect(folderHasBackButton(notes, notes, showPath: true), isTrue);
    expect(folderHasBackButton('/', notes, showPath: true), isFalse);
  });
}
