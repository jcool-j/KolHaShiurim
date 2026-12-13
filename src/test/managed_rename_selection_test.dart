import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/features/user_panel/screens/file_manager_screen.dart';

void main() {
  test('selects the stem and leaves the original extension for typing', () {
    const original = '🎙️ שיעור.יום א.MP3';
    final editing = managedRenameEditingValue(original, isFile: true);
    expect(editing.text, original);
    expect(editing.selection.textInside(editing.text), '🎙️ שיעור.יום א');
    expect(editing.selection.textAfter(editing.text), '.MP3');
    expect(
      editing.replaced(editing.selection, 'שיעור חדש').text,
      'שיעור חדש.MP3',
    );
  });

  test('selects all of dotted directories and extension-less file names', () {
    for (final (name, isFile) in [
      ('תיקייה.א', false),
      ('שיעור', true),
      ('.hidden', true),
    ]) {
      final editing = managedRenameEditingValue(name, isFile: isFile);
      expect(
        editing.selection,
        TextSelection(baseOffset: 0, extentOffset: name.length),
      );
    }
  });
}
