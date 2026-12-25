#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <functional>
#include <string>

#include "flutter_window.h"
#include "utils.h"

namespace {

constexpr const wchar_t kLibraryProperty[] = L"PaperBaseLibrary";

// The same for two starts that open the same library, and never 0.
size_t LibraryKey(const std::vector<std::string>& arguments) {
  std::string all;
  for (const std::string& argument : arguments) {
    all += argument + '\n';
  }
  wchar_t home[MAX_PATH] = L"";
  ::GetEnvironmentVariableW(L"PAPERBASE_HOME", home, MAX_PATH);
  return std::hash<std::string>{}(all + Utf8FromUtf16(home)) | 1;
}

BOOL CALLBACK RaiseWindowOf(HWND window, LPARAM key) {
  if (::GetPropW(window, kLibraryProperty) != reinterpret_cast<HANDLE>(key)) {
    return TRUE;
  }
  if (::IsIconic(window)) {
    ::ShowWindow(window, SW_RESTORE);
  }
  ::SetForegroundWindow(window);
  return FALSE;
}

// Two windows on one library would write over each other's changes, so a
// second start brings the first one's window forward and leaves.
bool IsOpenAlready(size_t key) {
  const std::wstring name = L"Local\\PaperBase-" + std::to_wstring(key);
  // Held until the process ends.
  HANDLE mutex = ::CreateMutexW(nullptr, FALSE, name.c_str());
  if (mutex == nullptr || ::WaitForSingleObject(mutex, 0) != WAIT_TIMEOUT) {
    return false;
  }
  if (!::EnumWindows(RaiseWindowOf, static_cast<LPARAM>(key))) {
    return true;
  }
  // No window: the first one is just closing, or not that far yet.
  return ::WaitForSingleObject(mutex, 5000) == WAIT_TIMEOUT;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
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

  const size_t library = LibraryKey(command_line_arguments);
  if (IsOpenAlready(library)) {
    ::CoUninitialize();
    return EXIT_SUCCESS;
  }

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"PaperBase", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);
  ::SetPropW(window.GetHandle(), kLibraryProperty,
             reinterpret_cast<HANDLE>(library));

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
