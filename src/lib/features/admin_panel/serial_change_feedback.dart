import 'package:flutter/material.dart';
import 'package:kol_hashiurim/services/device_service.dart';

final _volumeIdDownloadUri = Uri.https(
  'learn.microsoft.com',
  '/en-us/sysinternals/downloads/volumeid',
);

class SerialChangeFeedback {
  const SerialChangeFeedback(
    this.message, {
    this.downloadUri,
    this.executablePath,
  });

  final String message;
  final Uri? downloadUri;
  final String? executablePath;
}

/// Keep support instructions specific to the known cause; don't show raw
/// process output or claim that every VolumeID failure is due to elevation.
SerialChangeFeedback serialChangeFailureFeedback(
  Object error, {
  required bool runningAsAdmin,
}) {
  if (error is VolumeIdNotFoundException) {
    return SerialChangeFeedback(
      'לא נמצא Volumeid.exe. הורד את VolumeID מאתר Microsoft Sysinternals '
      'והצב את Volumeid.exe לצד kol_hashiurim.exe או בתיקייה שנמצאת ב-PATH.',
      downloadUri: _volumeIdDownloadUri,
    );
  }
  if (error is VolumeIdProcessException &&
      error.reason == VolumeIdFailureReason.licenseNotAccepted) {
    return SerialChangeFeedback(
      'לפני השימוש הראשון ב-VolumeID יש לעיין בתנאי הרישיון של '
      'Microsoft Sysinternals. תחת אותו חשבון Windows שמריץ את תוכנת הניהול, '
      'הפעל בעצמך את Volumeid.exe שהתקנת, בלי לציין כונן או מספר סידורי. '
      'עיין בתנאים שמוצגים ואשר אותם רק אם אתה מסכים. לאחר מכן נסה שוב. '
      'התוכנה אינה מאשרת את התנאים בשמך.',
      executablePath: error.executablePath,
    );
  }
  final reason = error is VolumeIdProcessException ? error.reason : null;
  if (reason == VolumeIdFailureReason.writeFailed ||
      (reason == VolumeIdFailureReason.accessDenied && runningAsAdmin)) {
    return const SerialChangeFeedback(
      'VolumeID לא הצליח לעדכן את המספר הסידורי בכונן. '
      'בדוק שההתקן מחובר ואינו מוגן מפני כתיבה. פרטים ביומן.',
    );
  }
  if (reason == VolumeIdFailureReason.elevationRequired || !runningAsAdmin) {
    return const SerialChangeFeedback(
      'שינוי מספר סידורי דורש הרשאות מנהל. לחץ לחיצה ימנית על סמל '
      'התוכנה במגש המערכת ובחר "יציאה". לאחר מכן לחץ לחיצה ימנית על '
      'קיצור הדרך של תוכנת הניהול ובחר "הפעל כמנהל".',
    );
  }
  return const SerialChangeFeedback(
    'שינוי המספר הסידורי נכשל. בדוק שההתקן מחובר וחפש פרטים ביומן.',
  );
}

class SerialChangeFeedbackView extends StatelessWidget {
  const SerialChangeFeedbackView({
    required this.feedback,
    required this.openDownload,
    required this.revealExecutable,
    super.key,
  });

  final SerialChangeFeedback feedback;
  final ValueChanged<Uri> openDownload;
  final ValueChanged<String> revealExecutable;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(
            feedback.message,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
        if (feedback.downloadUri case final uri?)
          TextButton.icon(
            onPressed: () => openDownload(uri),
            icon: const Icon(Icons.open_in_new),
            label: const Text('פתח את דף ההורדה של Microsoft'),
          ),
        if (feedback.executablePath case final path?)
          TextButton.icon(
            onPressed: () => revealExecutable(path),
            icon: const Icon(Icons.folder_open),
            label: const Text('הצג את Volumeid.exe בסייר הקבצים'),
          ),
      ],
    ),
  );
}
