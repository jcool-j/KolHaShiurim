#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>
#include <cstdlib>

#include "flutter_window.h"
#include "utils.h"

namespace {

// The class is manager-only and independent of the translated title. Looking
// it up by class doesn't require opening a potentially elevated process.
bool RequestExistingInstanceRestore() {
  const UINT message = RegisterWindowMessageW(kManagerRestoreMessageName);
  if (message == 0) return false;
  // A second launch can arrive while the first is registering its window.
  for (int attempt = 0; attempt < 40; ++attempt) {
    HWND window = FindWindowW(kManagerWindowClassName, nullptr);
    if (window != nullptr) {
      DWORD process_id = 0;
      if (GetWindowThreadProcessId(window, &process_id) != 0) {
        // A shell-launched copy can pass its foreground permission to the
        // resident manager. If Windows denies it, still request visibility.
        AllowSetForegroundWindow(process_id);
        if (PostMessageW(window, message, 0, 0)) return true;
      }
    }
    Sleep(100);
  }
  return false;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Prevent multiple instances of the app from running.
  // After "restart as administrator" the old process may still be closing:
  // wait briefly for its single-instance mutex to be released.
  auto arguments = GetCommandLineArguments();
  const auto has_argument = [&arguments](const char* name) {
    return std::find(arguments.begin(), arguments.end(), name) !=
           arguments.end();
  };
  const bool relaunch = has_argument("--elevated-relaunch");
  HANDLE hMutex = NULL;
  bool already_running = false;
  for (int attempt = 0; attempt < (relaunch ? 50 : 1); attempt++) {
    hMutex = CreateMutex(NULL, TRUE, L"KolHaShiurim.single.instance.mutex");
    DWORD error = GetLastError();
    already_running = (hMutex == NULL && error == ERROR_ACCESS_DENIED) ||
                      (hMutex != NULL && error == ERROR_ALREADY_EXISTS);
    if (!already_running) break;
    if (hMutex != NULL) CloseHandle(hMutex);
    hMutex = NULL;
    if (relaunch) Sleep(200);
  }
  if (already_running) {
    // Silent launches are used by Windows Startup and must not reveal the
    // manager. A timed-out elevation relaunch must not activate the old copy.
    if (has_argument("--silent") || has_argument("-s")) return EXIT_SUCCESS;
    if (relaunch) return EXIT_FAILURE;
    return RequestExistingInstanceRestore() ? EXIT_SUCCESS : EXIT_FAILURE;
  }
  if (hMutex == nullptr) return EXIT_FAILURE;

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(std::move(arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"kol_hashiurim", origin, size)) {
    if (hMutex != NULL) {
      ReleaseMutex(hMutex);
      CloseHandle(hMutex);
    }
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  BOOL message_status;
  while ((message_status = ::GetMessage(&msg, nullptr, 0, 0)) > 0) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  if (hMutex != NULL) {
    ReleaseMutex(hMutex);
    CloseHandle(hMutex);
  }

  ::CoUninitialize();
  return message_status == -1 ? EXIT_FAILURE : static_cast<int>(msg.wParam);
}
