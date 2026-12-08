#include "flutter_window.h"

#include <optional>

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
  // The Dart side already saved everything before asking to close. Shutting
  // the Flutter engine down politely can wait on isolates or native calls
  // that never return (for example a USB drive that is slow to answer), which
  // left the process alive for a long time. End the process right away.
  TerminateProcess(GetCurrentProcess(), 0);

  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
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
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
