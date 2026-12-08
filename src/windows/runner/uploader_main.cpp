#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <wchar.h>

#include <string>
#include <vector>

#include "flutter_window.h"
#include "utils.h"

namespace {

// Finds the top-level Flutter window of an already-running instance of this
// executable. The window title is set from Dart ("קול השיעורים") after
// startup, so matching the compile-time title never finds the window; match
// the owning process's executable name instead (#43).
struct ExistingWindowSearch {
  DWORD currentPid;
  const wchar_t* exeName;
  HWND result;
};

BOOL CALLBACK FindExistingWindowProc(HWND hwnd, LPARAM lParam) {
  ExistingWindowSearch* search =
      reinterpret_cast<ExistingWindowSearch*>(lParam);
  wchar_t className[256];
  if (GetClassNameW(hwnd, className, 256) == 0 ||
      wcscmp(className, L"FLUTTER_RUNNER_WIN32_WINDOW") != 0) {
    return TRUE;
  }
  DWORD pid = 0;
  GetWindowThreadProcessId(hwnd, &pid);
  if (pid == 0 || pid == search->currentPid) {
    return TRUE;
  }
  HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (process == NULL) {
    return TRUE;
  }
  wchar_t imagePath[MAX_PATH];
  DWORD imagePathSize = MAX_PATH;
  bool matches = false;
  if (QueryFullProcessImageNameW(process, 0, imagePath, &imagePathSize)) {
    const wchar_t* baseName = wcsrchr(imagePath, L'\\');
    baseName = baseName != NULL ? baseName + 1 : imagePath;
    matches = _wcsicmp(baseName, search->exeName) == 0;
  }
  CloseHandle(process);
  if (matches) {
    search->result = hwnd;
    return FALSE;
  }
  return TRUE;
}

// Brings the window of the already-running instance of this executable to the
// foreground. Does nothing when no such window exists.
void FocusExistingInstance(const wchar_t* exeName) {
  ExistingWindowSearch search{GetCurrentProcessId(), exeName, NULL};
  EnumWindows(FindExistingWindowProc, reinterpret_cast<LPARAM>(&search));
  if (search.result == NULL) {
    return;
  }
  if (IsIconic(search.result)) {
    ShowWindow(search.result, SW_RESTORE);
  } else {
    ShowWindow(search.result, SW_SHOW);
  }
  SetForegroundWindow(search.result);
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Prevent multiple instances of the app from running.
  // After "restart as administrator" the old process may still be closing:
  // wait briefly for its single-instance mutex to be released.
  const bool relaunch =
      wcsstr(command_line, L"--elevated-relaunch") != nullptr;
  HANDLE hMutex = NULL;
  bool already_running = false;
  for (int attempt = 0; attempt < (relaunch ? 50 : 1); attempt++) {
    hMutex = CreateMutex(NULL, TRUE, L"KolHaShiurim.uploader.single.instance.mutex");
    DWORD error = GetLastError();
    already_running = (hMutex == NULL && error == ERROR_ACCESS_DENIED) ||
                      (hMutex != NULL && error == ERROR_ALREADY_EXISTS);
    if (!already_running) break;
    if (hMutex != NULL) CloseHandle(hMutex);
    hMutex = NULL;
    if (relaunch) Sleep(200);
  }
  if (already_running) {
    FocusExistingInstance(L"kol_hashiurim_uploader.exe");
    return EXIT_FAILURE;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  // This executable always starts the app in uploader mode.
  command_line_arguments.push_back("--uploader");

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"kol_hashiurim_uploader", origin, size)) {
    if (hMutex != NULL) {
      ReleaseMutex(hMutex);
      CloseHandle(hMutex);
    }
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);
  window.SetCloseWatchdog(10000);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  // Do not wait for the Flutter engine and plugins to shut down: end now.
  TerminateProcess(GetCurrentProcess(), 0);

  if (hMutex != NULL) {
    ReleaseMutex(hMutex);
    CloseHandle(hMutex);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
