import 'dart:io';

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

  test('unknown VolumeID failure preserves known non-elevation guidance', () {
    final result = ProcessResult(1, 1, '', 'internal detail');
    final message = serialChangeFailureMessage(
      VolumeIdProcessException(classifyVolumeIdFailure(result)!, result),
      runningAsAdmin: false,
    );
    expect(message, contains('במגש המערכת ובחר "יציאה"'));
    expect(message, contains('הפעל כמנהל'));
    expect(message, isNot(contains('internal detail')));
  });

  test(
    'unaccepted Sysinternals license tells the admin to accept it personally',
    () {
      final result = ProcessResult(
        1,
        1,
        'Volumeid v2.1\r\n',
        'This is the first run of this program. You must accept EULA to continue.',
      );
      for (final elevated in [true, false]) {
        final message = serialChangeFailureMessage(
          VolumeIdProcessException(classifyVolumeIdFailure(result)!, result),
          runningAsAdmin: elevated,
        );
        expect(message, contains('Microsoft'));
        expect(message, contains('Sysinternals'));
        expect(message, contains('Volumeid.exe'));
        expect(message, contains('בעצמך'));
        expect(message, contains('אותו חשבון Windows'));
        expect(message, contains('בלי לציין כונן או מספר סידורי'));
        expect(message, isNot(contains('הרשאות מנהל')));
      }
    },
  );

  test('access denied while elevated does not blame elevation', () {
    final message = serialChangeFailureMessage(
      VolumeIdProcessException(
        VolumeIdFailureReason.accessDenied,
        ProcessResult(1, 1, '', ''),
      ),
      runningAsAdmin: true,
    );
    expect(message, contains('ביומן'));
    expect(message, isNot(contains('הרשאות מנהל')));
  });

  test('access denied without elevation suggests running as administrator', () {
    final message = serialChangeFailureMessage(
      VolumeIdProcessException(
        VolumeIdFailureReason.accessDenied,
        ProcessResult(1, 1, '', ''),
      ),
      runningAsAdmin: false,
    );
    expect(message, contains('הפעל כמנהל'));
  });

  test('known write failure is not mislabeled as non-elevation', () {
    final message = serialChangeFailureMessage(
      VolumeIdProcessException(
        VolumeIdFailureReason.writeFailed,
        ProcessResult(1, 1, '', 'internal detail'),
      ),
      runningAsAdmin: false,
    );
    expect(message, contains('כתיבה'));
    expect(message, isNot(contains('הפעל כמנהל')));
    expect(message, isNot(contains('internal detail')));
  });

  test('unknown VolumeID failure while elevated refers to the log', () {
    final result = ProcessResult(1, 1, '', 'internal detail');
    final message = serialChangeFailureMessage(
      VolumeIdProcessException(classifyVolumeIdFailure(result)!, result),
      runningAsAdmin: true,
    );
    expect(message, contains('ביומן'));
    expect(message, isNot(contains('הרשאות מנהל')));
    expect(message, isNot(contains('internal detail')));
  });
}
