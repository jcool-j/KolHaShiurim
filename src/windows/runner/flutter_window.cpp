#include "flutter_window.h"

#include <optional>

#ifdef KHS_MANAGER_RUNNER
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#endif

#include "flutter/generated_plugin_registrant.h"

namespace {
constexpr UINT_PTR kCloseWatchdogTimerId = 0x4B48;
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

#ifdef KHS_MANAGER_RUNNER
  restore_message_ = RegisterWindowMessageW(kManagerRestoreMessageName);
  // A normal desktop shortcut can reach an elevated resident manager. Allow
  // only this no-payload request. It cannot unlock the app or do admin work.
  if (restore_message_ != 0 &&
      !ChangeWindowMessageFilterEx(GetHandle(), restore_message_, MSGFLT_ALLOW,
                                  nullptr)) {
    OutputDebugStringW(L"KolHaShiurim: cannot allow cross-integrity restore\n");
  }
#endif

  // NOTE: Removed the SetNextFrameCallback that unconditionally called Show().
  // Calling Show() here caused the native window to become visible as soon as
  // the first frame completed, producing a visible "flash" even when the
  // application intended to start hidden (silent/tray mode). The window will
  // now remain hidden until an explicit call to Show() is made (for example,
  // from Dart via the window_manager plugin).
  //
  // If you want to conditionally show on first frame, implement a flag in
  // your native runner or expose a mechanism that checks an environment
  // variable or command-line argument and calls Show() only when desired.

  // Ensure a frame is pending — no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  // Win32Window::Create() calls Destroy() before creating the HWND, so this
  // hook must remain safe during startup as well as actual window teardown.
  flutter_controller_.reset();

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
#ifdef KHS_MANAGER_RUNNER
  if (restore_message_ != 0 && message == restore_message_) {
    if (wparam == 0 && lparam == 0 && flutter_controller_) {
      // Flutter retains the newest request until Dart installs its handler.
      // Showing the window is Dart's job, so it uses the tray sign-in path.
      flutter::MethodChannel<> channel(
          flutter_controller_->engine()->messenger(),
          "kol_hashiurim/manager_activation",
          &flutter::StandardMethodCodec::GetInstance());
      channel.InvokeMethod("restore", nullptr);
    }
    return 0;
  }
#endif
  if (message == WM_CLOSE && close_watchdog_ms_ > 0) {
    SetTimer(hwnd, kCloseWatchdogTimerId, close_watchdog_ms_, nullptr);
  } else if (message == WM_TIMER && wparam == kCloseWatchdogTimerId) {
    TerminateProcess(GetCurrentProcess(), 0);
    return 0;
  }

  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (flutter_controller_ && flutter_controller_->engine()) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
