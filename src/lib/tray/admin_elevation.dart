import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:win32/win32.dart' as win32;

import 'package:kol_hashiurim/tray/window_actions.dart';

/// Argument the elevated copy gets, so it waits for the old copy to close.
const elevatedRelaunchArgument = '--elevated-relaunch';

typedef _IsUserAnAdminNative = ffi.Int32 Function();
typedef _IsUserAnAdminDart = int Function();

/// True when this process runs with administrator rights. Returns true on
/// other systems (nothing to ask there) and when the check itself fails.
bool isRunningAsAdmin() {
  if (!Platform.isWindows) return true;
  try {
    final lib = ffi.DynamicLibrary.open('shell32.dll');
    final fn = lib.lookupFunction<_IsUserAnAdminNative, _IsUserAnAdminDart>(
      'IsUserAnAdmin',
    );
    return fn() != 0;
  } catch (_) {
    return true;
  }
}

/// Starts this program again with the Windows administrator prompt (UAC).
/// Returns false when the user said no or Windows refused.
bool relaunchAsAdmin() {
  if (!Platform.isWindows) return false;
  final verb = 'runas'.toNativeUtf16(allocator: calloc);
  final file = Platform.resolvedExecutable.toNativeUtf16(allocator: calloc);
  final params = elevatedRelaunchArgument.toNativeUtf16(allocator: calloc);
  try {
    // ShellExecute returns a value above 32 on success.
    final result = win32.ShellExecute(
      0,
      verb,
      file,
      params,
      ffi.nullptr.cast<Utf16>(),
      win32.SW_SHOWNORMAL,
    );
    return result > 32;
  } finally {
    calloc.free(verb);
    calloc.free(file);
    calloc.free(params);
  }
}

/// Asks, once when the management program opens, to restart with
/// administrator rights. Changing a drive serial number needs them.
Future<void> askForAdminIfNeeded(BuildContext? context) async {
  if (context == null || !context.mounted || isRunningAsAdmin()) return;
  final restart = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('הרצה כמנהל'),
        content: const Text(
          'התוכנה פועלת כרגע בלי הרשאות מנהל. שינוי מספר סידורי של התקן '
          'דורש הרשאות מנהל. להפעיל מחדש כמנהל עכשיו?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('המשך בלי מנהל'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('הפעל מחדש כמנהל'),
          ),
        ],
      ),
    ),
  );
  if (restart == true && relaunchAsAdmin()) {
    await WindowActions.exitApp();
  }
}
