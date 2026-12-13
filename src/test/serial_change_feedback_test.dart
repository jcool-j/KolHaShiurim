import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/features/admin_panel/serial_change_feedback.dart';
import 'package:kol_hashiurim/services/device_service.dart';

void main() {
  const installedPath =
      r'C:\Program Files\קול השיעורים, ניהול & תמיכה\Volumeid.exe';

  test('missing VolumeID reports the tool even without elevation', () {
    for (final elevated in [true, false]) {
      final feedback = serialChangeFailureFeedback(
        const VolumeIdNotFoundException(),
        runningAsAdmin: elevated,
      );
      expect(feedback.message, contains('Volumeid.exe'));
      expect(feedback.message, contains('Microsoft Sysinternals'));
      expect(
        feedback.downloadUri?.toString(),
        'https://learn.microsoft.com/en-us/sysinternals/downloads/volumeid',
      );
      expect(feedback.executablePath, isNull);
      expect(feedback.message, isNot(contains('הרשאות מנהל')));
    }
  });

  test('unknown VolumeID failure preserves known non-elevation guidance', () {
    final result = ProcessResult(1, 1, '', 'internal detail');
    final feedback = serialChangeFailureFeedback(
      VolumeIdProcessException(classifyVolumeIdFailure(result)!, result),
      runningAsAdmin: false,
    );
    expect(feedback.message, contains('במגש המערכת ובחר "יציאה"'));
    expect(feedback.message, contains('הפעל כמנהל'));
    expect(feedback.message, isNot(contains('internal detail')));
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
        final feedback = serialChangeFailureFeedback(
          VolumeIdProcessException(
            classifyVolumeIdFailure(result)!,
            result,
            executablePath: installedPath,
          ),
          runningAsAdmin: elevated,
        );
        expect(feedback.message, contains('Microsoft'));
        expect(feedback.message, contains('Sysinternals'));
        expect(feedback.message, contains('Volumeid.exe'));
        expect(feedback.message, contains('בעצמך'));
        expect(feedback.message, contains('אותו חשבון Windows'));
        expect(feedback.executablePath, installedPath);
        expect(feedback.downloadUri, isNull);
        expect(feedback.message, contains('בלי לציין כונן או מספר סידורי'));
        expect(feedback.message, isNot(contains('הרשאות מנהל')));
      }
    },
  );

  test('access denied while elevated does not blame elevation', () {
    final feedback = serialChangeFailureFeedback(
      VolumeIdProcessException(
        VolumeIdFailureReason.accessDenied,
        ProcessResult(1, 1, '', ''),
      ),
      runningAsAdmin: true,
    );
    expect(feedback.message, contains('ביומן'));
    expect(feedback.message, isNot(contains('הרשאות מנהל')));
  });

  test('access denied without elevation suggests running as administrator', () {
    final feedback = serialChangeFailureFeedback(
      VolumeIdProcessException(
        VolumeIdFailureReason.accessDenied,
        ProcessResult(1, 1, '', ''),
      ),
      runningAsAdmin: false,
    );
    expect(feedback.message, contains('הפעל כמנהל'));
  });

  test('known write failure is not mislabeled as non-elevation', () {
    final feedback = serialChangeFailureFeedback(
      VolumeIdProcessException(
        VolumeIdFailureReason.writeFailed,
        ProcessResult(1, 1, '', 'internal detail'),
      ),
      runningAsAdmin: false,
    );
    expect(feedback.message, contains('כתיבה'));
    expect(feedback.message, isNot(contains('הפעל כמנהל')));
    expect(feedback.message, isNot(contains('internal detail')));
  });

  test('unknown VolumeID failure while elevated refers to the log', () {
    final result = ProcessResult(1, 1, '', 'internal detail');
    final feedback = serialChangeFailureFeedback(
      VolumeIdProcessException(classifyVolumeIdFailure(result)!, result),
      runningAsAdmin: true,
    );
    expect(feedback.message, contains('ביומן'));
    expect(feedback.message, isNot(contains('הרשאות מנהל')));
    expect(feedback.message, isNot(contains('internal detail')));
  });

  testWidgets('failure actions forward only the exact path or official URL', (
    tester,
  ) async {
    final openedUrls = <Uri>[];
    final revealedPaths = <String>[];
    Future<void> show(Object error) => tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: SerialChangeFeedbackView(
              feedback: serialChangeFailureFeedback(
                error,
                runningAsAdmin: true,
              ),
              openDownload: openedUrls.add,
              revealExecutable: revealedPaths.add,
            ),
          ),
        ),
      ),
    );
    final reveal = find.widgetWithText(
      TextButton,
      'הצג את Volumeid.exe בסייר הקבצים',
    );
    final download = find.widgetWithText(
      TextButton,
      'פתח את דף ההורדה של Microsoft',
    );
    final result = ProcessResult(1, 1, '', '');
    await show(
      VolumeIdProcessException(
        VolumeIdFailureReason.licenseNotAccepted,
        result,
        executablePath: installedPath,
      ),
    );
    expect(download, findsNothing);
    expect(revealedPaths, isEmpty);
    await tester.tap(reveal);
    expect(revealedPaths, [installedPath]);
    expect(openedUrls, isEmpty);

    await show(const VolumeIdNotFoundException());
    expect(reveal, findsNothing);
    await tester.tap(download);
    expect(openedUrls.map((uri) => uri.toString()), [
      'https://learn.microsoft.com/en-us/sysinternals/downloads/volumeid',
    ]);
    expect(revealedPaths, [installedPath]);

    for (final reason in VolumeIdFailureReason.values) {
      await show(VolumeIdProcessException(reason, result));
      expect(reveal, findsNothing);
      expect(download, findsNothing);
    }
    await show(
      VolumeIdProcessException(
        VolumeIdFailureReason.writeFailed,
        result,
        executablePath: installedPath,
      ),
    );
    expect(reveal, findsNothing);
    expect(download, findsNothing);
  });
}
