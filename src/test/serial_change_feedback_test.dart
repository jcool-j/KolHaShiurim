import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/features/admin_panel/device_management_tab.dart';
import 'package:kol_hashiurim/services/device_service.dart';

void main() {
  test('missing VolumeID reports the tool even without elevation', () {
    for (final elevated in [true, false]) {
      final message = serialChangeFailureMessage(
        const VolumeIdNotFoundException(),
        runningAsAdmin: elevated,
      );
      expect(message, contains('Volumeid.exe'));
      expect(message, contains('Microsoft Sysinternals'));
      expect(message, isNot(contains('הרשאות מנהל')));
    }
  });

  test('known non-elevation suggests running the manager as administrator', () {
    final message = serialChangeFailureMessage(
      Exception('internal detail'),
      runningAsAdmin: false,
    );
    expect(message, contains('במגש המערכת ובחר "יציאה"'));
    expect(message, contains('הפעל כמנהל'));
    expect(message, isNot(contains('internal detail')));
  });

  test('unknown failure while elevated refers to the log', () {
    final message = serialChangeFailureMessage(
      Exception('internal detail'),
      runningAsAdmin: true,
    );
    expect(message, contains('ביומן'));
    expect(message, isNot(contains('הרשאות מנהל')));
    expect(message, isNot(contains('internal detail')));
  });
}
