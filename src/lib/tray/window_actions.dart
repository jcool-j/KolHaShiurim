import 'dart:async';
import 'dart:io' show Platform, exit;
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

  /// Quick cleanup run before the process ends (for example flushing the log).
  static Future<void> Function()? onBeforeExit;

  /// True in the uploader program (kol_hashiurim_uploader.exe). The uploader
  /// is always a normal window: never full screen, never always on top.
  static bool isUploader = false;
  static bool _exiting = false;
  static final List<Future<void>> _pendingBeforeExit = [];

  /// Work that must finish before the uploader window is destroyed, such as
  /// deleting the source file chosen for deletion after an upload.
  static void trackBeforeExit(Future<void> work) {
    _pendingBeforeExit.add(work);
    work.whenComplete(() => _pendingBeforeExit.remove(work));
  }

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
    // Idempotent: logout and the window close event can both ask to exit.
    if (_exiting) return;
    _exiting = true;
    try {
      if (_pendingBeforeExit.isNotEmpty) {
        await Future.wait(
          List.of(_pendingBeforeExit),
        ).timeout(const Duration(seconds: 4));
      }
    } catch (_) {
      // Do not block closing when the pending work hangs or fails.
    }
    try {
      if (await windowManager.isFullScreen()) {
        await windowManager.setFullScreen(false);
      }
      await windowManager.setAlwaysOnTop(false);
    } catch (_) {
      // Ignore: the window is being closed anyway.
    }
    await _runBeforeExit();
    try {
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    } catch (_) {
      _killProcess();
    }
    // Backstop: the native runner ends the process when the window is gone.
    // If that did not happen, end it here instead of waiting on shutdown.
    Timer(const Duration(seconds: 3), _killProcess);
  }

  static Future<void> _runBeforeExit() async {
    try {
      await onBeforeExit?.call().timeout(const Duration(seconds: 2));
    } catch (_) {
      // Never block closing on cleanup.
    }
  }

  /// Ends the process at once, without waiting for isolates or plugins.
  static void _killProcess() {
    if (Platform.isWindows) {
      win32.TerminateProcess(win32.GetCurrentProcess(), 0);
    }
    exit(0);
  }

  static Future<void> showAdminPanel() async {
    await _switchToAdminMode();
    router.go('/admin');
    await windowManager.show();
    await windowManager.focus();
  }

  static Future<void> showUserPanel() async {
    if (isUploader) {
      // Uploader: keep a normal window so other programs stay reachable.
      await _switchToUploaderMode();
      router.go('/user');
      await windowManager.show();
      await windowManager.focus();
      return;
    }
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
    await _runBeforeExit();
    try {
      await trayManager.destroy().timeout(const Duration(seconds: 2));
    } catch (_) {
      // The tray icon disappears with the process anyway.
    }
    try {
      await windowManager.destroy();
    } finally {
      Timer(const Duration(seconds: 3), _killProcess);
    }
  }
}

class _WindowListener extends WindowListener {
  @override
  void onWindowClose() {
    if (WindowActions.isUploader) {
      WindowActions.exitUploader();
      return;
    }
    WindowActions.onWindowCloseCallback?.call();
  }

  @override
  void onWindowFocus() {}
}
