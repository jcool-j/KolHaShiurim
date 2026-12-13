import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win32;

/// Uses the filesystem's no-replace rename. Do not fall back to Dart rename,
/// which may replace an existing destination.
bool get canRenameManagedEntry => Platform.isWindows;

/// Returns false if the destination already exists.
bool renameManagedEntryWithoutReplacing(String source, String destination) {
  if (!canRenameManagedEntry) {
    throw UnsupportedError('No native no-replace rename on this platform.');
  }
  final from = source.toNativeUtf16();
  final to = destination.toNativeUtf16();
  try {
    // In particular do not pass MOVEFILE_REPLACE_EXISTING or ALLOW_COPY.
    if (win32.MoveFileEx(from, to, 0) != 0) return true;
    final error = win32.GetLastError();
    if (error == win32.ERROR_ALREADY_EXISTS ||
        error == win32.ERROR_FILE_EXISTS ||
        FileSystemEntity.typeSync(destination, followLinks: false) !=
            FileSystemEntityType.notFound) {
      return false;
    }
    throw FileSystemException(
      'Could not rename the entry',
      source,
      OSError('MoveFileExW', error),
    );
  } finally {
    calloc.free(from);
    calloc.free(to);
  }
}

/// Refuses links and Windows reparse points, including junctions.
bool isOrdinaryManagedEntry(String path) {
  if (!Platform.isWindows) {
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    return type == FileSystemEntityType.directory ||
        type == FileSystemEntityType.file;
  }
  final native = path.toNativeUtf16();
  try {
    final attributes = win32.GetFileAttributes(native);
    return attributes != 0xffffffff &&
        (attributes & win32.FILE_ATTRIBUTE_REPARSE_POINT) == 0;
  } finally {
    calloc.free(native);
  }
}
