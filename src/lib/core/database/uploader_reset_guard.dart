import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win32;

class UploaderResetBlocked implements Exception {
  const UploaderResetBlocked();
}

/// Reserves the same named object the Windows uploader runner uses, including
/// older versions. The runner checks whether the object exists, so we need to
/// hold its handle until reset ends, not acquire thread-bound mutex ownership.
Future<T> withoutWindowsUploader<T>(Future<T> Function() action) async {
  if (!Platform.isWindows) {
    throw UnsupportedError('The Manager reset requires Windows.');
  }
  final kernel = DynamicLibrary.open('kernel32.dll');
  final getLastError = kernel.lookupFunction<Uint32 Function(), int Function()>(
    'GetLastError',
    isLeaf: true,
  );
  final createMutex = kernel
      .lookupFunction<
        IntPtr Function(Pointer<Void>, Int32, Pointer<Utf16>),
        int Function(Pointer<Void>, int, Pointer<Utf16>)
      >('CreateMutexW', isLeaf: true);
  final name = 'KolHaShiurim.uploader.single.instance.mutex'.toNativeUtf16(
    allocator: calloc,
  );
  int handle;
  int status;
  try {
    handle = createMutex(nullptr, 0, name);
    status = getLastError();
  } finally {
    calloc.free(name);
  }
  try {
    // Access denied can indicate a running elevated copy. All other system
    // errors also stop reset, because we cannot verify exclusion.
    if (handle == 0 || status == win32.ERROR_ALREADY_EXISTS) {
      throw const UploaderResetBlocked();
    }
    return await action();
  } finally {
    if (handle != 0) win32.CloseHandle(handle);
  }
}
