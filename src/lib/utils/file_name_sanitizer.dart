import 'dart:io';

import 'package:path/path.dart' as p;

/// Matches Windows reserved device names (CON, PRN, AUX, NUL, COM1-COM9,
/// LPT1-LPT9), optionally followed by an extension. Windows refuses to
/// create files with these names, so they must not pass sanitization.
final RegExp _windowsReservedName = RegExp(
  r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)',
  caseSensitive: false,
);

/// Maximum length of a sanitized file name, matching the limit the
/// waiting room enforces on uploaded file names.
const int maxFileNameLength = 200;

String sanitizeFileName(String name, {String fallback = 'untitled'}) {
  var sanitized = name.trim();
  if (sanitized.isEmpty) {
    return fallback;
  }

  final invalidChars = Platform.isWindows
      ? RegExp(r'[\\/:*?"<>|]')
      : RegExp(r'[\\/]');
  sanitized = sanitized.replaceAll(invalidChars, '');
  sanitized = sanitized.replaceAll(RegExp(r'[\u0000-\u001F]'), '');
  sanitized = sanitized.trim();
  sanitized = sanitized.replaceAll(RegExp(r'[\. ]+$'), '');

  if (sanitized.isEmpty || _windowsReservedName.hasMatch(sanitized)) {
    return fallback;
  }

  if (sanitized.length > maxFileNameLength) {
    final extension = p.extension(sanitized);
    final keepExtension =
        extension.isNotEmpty && extension.length < maxFileNameLength;
    final base = keepExtension
        ? sanitized.substring(0, maxFileNameLength - extension.length)
        : sanitized.substring(0, maxFileNameLength);
    sanitized =
        base.replaceAll(RegExp(r'[\. ]+$'), '') + (keepExtension ? extension : '');
  }

  return sanitized.isEmpty ? fallback : sanitized;
}
