import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win32;

/// Publishes a prepared file into a free name on the same volume.
/// Returns false if something else already owns the destination.
Future<bool> moveFileWithoutReplacing(File source, File destination) async {
  if (await FileSystemEntity.type(destination.path, followLinks: false) !=
      FileSystemEntityType.notFound) {
    return false;
  }
  if (Platform.isWindows) {
    final from = source.path.toNativeUtf16();
    final to = destination.path.toNativeUtf16();
    try {
      if (win32.MoveFile(from, to) != 0) return true;
      final error = win32.GetLastError();
      if (error == win32.ERROR_ALREADY_EXISTS ||
          error == win32.ERROR_FILE_EXISTS ||
          await FileSystemEntity.type(destination.path, followLinks: false) !=
              FileSystemEntityType.notFound) {
        return false;
      }
      throw FileSystemException(
        'Cannot publish recording',
        destination.path,
        OSError('MoveFile', error),
      );
    } finally {
      calloc.free(from);
      calloc.free(to);
    }
  }

  // Reserve the name atomically on hosts where Dart's rename can replace it.
  try {
    await destination.create(exclusive: true);
  } on PathExistsException {
    return false;
  }
  try {
    await source.rename(destination.path);
    return true;
  } catch (_) {
    await destination.delete().catchError((Object _) => destination);
    rethrow;
  }
}
