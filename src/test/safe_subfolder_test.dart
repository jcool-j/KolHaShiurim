import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/utils/safe_subfolder.dart';

void main() {
  test('cleanSubfolder accepts relative paths and rejects escapes', () {
    expect(cleanSubfolder('a/b'), 'a/b');
    expect(cleanSubfolder(r'a\b'), 'a/b');
    expect(cleanSubfolder('a/../b'), 'b');
    expect(cleanSubfolder('../x'), isNull);
    expect(cleanSubfolder('/etc'), isNull);
    expect(cleanSubfolder(r'C:\x'), isNull);
  });

  test('joinInside stays inside the base', () {
    expect(joinInside('/base', 'a'), isNotNull);
    expect(joinInside('/base', '../other'), isNull);
  });
}
