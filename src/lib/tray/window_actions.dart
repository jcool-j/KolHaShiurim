import 'dart:io' show Platform;
import 'dart:ffi' as dart_ffi;
import 'package:ffi/ffi.dart';
import 'package:go_router/go_router.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';
import 'package:flutter/services.dart';
import 'package:win32/win32.dart' as win32;

class WindowActions {
  static late GoRouter router;
  static VoidCallback? onWindowCloseCallback;

  static Future<void> init() async {
    await windowManager.setPreventClose(true);
    windowManager.addListener(_WindowListener());
  }

  static void _forceShowOnTop() {
    if (!Platform.isWindows) return;

    final ptrTitle = 'קול השיעורים'.toNativeUtf16(allocator: calloc);

    final hwnd = win32.FindWindow(dart_ffi.nullptr.cast<Utf16>(), ptrTitle);
    calloc.free(ptrTitle);

    if (hwnd == 0) return;

    win32.SetWindowPos(
      hwnd,
      win32.HWND_TOPMOST,
      0,
      0,
      0,
      0,
      win32.SWP_NOMOVE | win32.SWP_NOSIZE | win32.SWP_SHOWWINDOW,
    );
    win32.SetForegroundWindow(hwnd);
  }

  static Future<void> _switchToAdminMode() async {
    if (await windowManager.isFullScreen()) {
      await windowManager.setFullScreen(false);
    }
    await windowManager.setAlwaysOnTop(false);
    await windowManager.setResizable(true);

    if (!Platform.isWindows) {
      try {
        await windowManager.setMovable(true);
      } on MissingPluginException {
        // Plugin not available on this platform/runtime.
      }
    }

    await windowManager.setTitleBarStyle(TitleBarStyle.normal);
    await windowManager.setSize(const Size(1280, 720));
    await windowManager.center();
  }

  static Future<void> _switchToKioskMode() async {
    await windowManager.setAlwaysOnTop(true);
    await windowManager.setFullScreen(true);
    await windowManager.setResizable(false);

    if (!Platform.isWindows) {
      try {
        await windowManager.setMovable(false);
      } on MissingPluginException {
        // Plugin not available on this platform/runtime.
      }
    }

    await windowManager.setTitleBarStyle(TitleBarStyle.hidden);
  }

  /// Uploader program: a normal maximized window with a title bar, so the
  /// recorder can always minimize or close it. Not full screen, not always on
  /// top.
  static Future<void> _switchToUploaderMode() async {
    if (await windowManager.isFullScreen()) {
      await windowManager.setFullScreen(false);
    }
    await windowManager.setAlwaysOnTop(false);
    await windowManager.setResizable(true);
    await windowManager.setTitleBarStyle(TitleBarStyle.normal);
    await windowManager.maximize();
  }

  /// Uploader program: window on the scan screen.
  static Future<void> showScanScreen() async {
    await _switchToUploaderMode();
    router.go('/scan');
    await windowManager.show();
    await windowManager.focus();
  }

  /// Uploader program: close the window and end the process, so the kiosk
  /// shows again.
  static Future<void> exitUploader() async {
    await windowManager.setPreventClose(false);
    await windowManager.destroy();
  }

  static Future<void> showAdminPanel() async {
    await _switchToAdminMode();
    router.go('/admin');
    await windowManager.show();
    await windowManager.focus();
  }

  static Future<void> showUserPanel() async {
    await _switchToKioskMode();
    router.go('/user');
    await windowManager.show();
    await windowManager.focus();
    _forceShowOnTop();
  }

  static Future<void> hide({bool resizeToAdmin = true}) async {
    if (resizeToAdmin) {
      await _switchToAdminMode();
    } else {
      await windowManager.setAlwaysOnTop(false);
    }
    await windowManager.hide();
  }

  static Future<void> exitApp() async {
    await trayManager.destroy();
    await windowManager.destroy();
  }
}

class _WindowListener extends WindowListener {
  @override
  void onWindowClose() {
    WindowActions.onWindowCloseCallback?.call();
  }

  @override
  void onWindowFocus() {}
}
