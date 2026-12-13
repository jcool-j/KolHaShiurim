import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart' as win32;

typedef _CreateItemIdNative = Pointer<Void> Function(Pointer<Utf16>);
typedef _CreateItemIdDart = Pointer<Void> Function(Pointer<Utf16>);
typedef _SelectItemNative =
    Int32 Function(Pointer<Void>, Uint32, Pointer<Pointer<Void>>, Uint32);
typedef _SelectItemDart =
    int Function(Pointer<Void>, int, Pointer<Pointer<Void>>, int);

/// Reveals the VolumeID file used in the failed attempt. Do not look up another
/// copy on PATH if it has since been moved or deleted.
Future<void> revealVolumeIdInExplorer(
  String executablePath, {
  Future<void> Function(String)? selectFile,
}) async {
  if (!p.isAbsolute(executablePath) ||
      p.basename(executablePath).toLowerCase() != 'volumeid.exe') {
    throw ArgumentError.value(executablePath, 'executablePath');
  }
  if (!await File(executablePath).exists() ||
      await File(executablePath).length() == 0) {
    throw FileSystemException(
      'Volumeid.exe is no longer available',
      executablePath,
    );
  }
  await (selectFile ?? _selectInExplorer)(executablePath);
}

Future<void> _selectInExplorer(String path) =>
    Isolate.run(() => _selectInExplorerSync(path));

void _selectInExplorerSync(String path) {
  if (!Platform.isWindows) {
    throw UnsupportedError(
      'File Explorer selection is only available on Windows.',
    );
  }

  // Select an item by its filesystem path, with no command string or process
  // launch. A single PIDL with a zero item count selects it in its parent.
  final shell = DynamicLibrary.open('shell32.dll');
  final createItemId = shell
      .lookupFunction<_CreateItemIdNative, _CreateItemIdDart>(
        'ILCreateFromPathW',
      );
  final selectItem = shell.lookupFunction<_SelectItemNative, _SelectItemDart>(
    'SHOpenFolderAndSelectItems',
  );
  final init = win32.CoInitializeEx(nullptr, win32.COINIT_APARTMENTTHREADED);
  if (win32.FAILED(init) && init != win32.RPC_E_CHANGED_MODE) {
    throw win32.WindowsException(init);
  }

  try {
    final nativePath = path.toNativeUtf16();
    try {
      final item = createItemId(nativePath);
      if (item == nullptr) {
        throw FileSystemException(
          'File Explorer could not find the item',
          path,
        );
      }
      try {
        final result = selectItem(item, 0, nullptr, 0);
        if (win32.FAILED(result)) throw win32.WindowsException(result);
      } finally {
        win32.CoTaskMemFree(item);
      }
    } finally {
      malloc.free(nativePath);
    }
  } finally {
    // Balance S_OK and S_FALSE, but not an already initialized thread when
    // CoInitializeEx returned RPC_E_CHANGED_MODE.
    if (!win32.FAILED(init)) win32.CoUninitialize();
  }
}
