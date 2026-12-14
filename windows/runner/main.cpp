#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <ole2.h>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  auto arguments = GetCommandLineArguments();
  std::vector<std::string> shared_files;
  if (!arguments.empty() && arguments.front() == "--share") {
    shared_files.assign(arguments.begin() + 1, arguments.end());
    arguments.clear();
    if (const HWND running =
            ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"Datadash Open")) {
      std::string paths;
      for (const auto& path : shared_files) {
        paths.append(path);
        paths.push_back('\0');
      }
      DWORD_PTR accepted = FALSE;
      if (!paths.empty() && paths.size() <= FlutterWindow::kMaxShareBytes) {
        COPYDATASTRUCT data{FlutterWindow::kShareData,
                            static_cast<DWORD>(paths.size()), paths.data()};
        ::SendMessageTimeoutW(running, WM_COPYDATA, 0,
                              reinterpret_cast<LPARAM>(&data),
                              SMTO_ABORTIFHUNG, 2000, &accepted);
      }
      if (!accepted && !paths.empty()) {
        ::MessageBoxW(nullptr, L"Datadash is busy. Try sending the files again.",
                      L"Send with Datadash", MB_OK | MB_ICONWARNING);
        return EXIT_FAILURE;
      }
      if (::IsIconic(running)) ::ShowWindow(running, SW_RESTORE);
      ::SetForegroundWindow(running);
      return EXIT_SUCCESS;
    }
  }
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // OLE initializes a single-threaded COM apartment and enables Shell drops.
  const HRESULT ole = ::OleInitialize(nullptr);

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(std::move(arguments));

  FlutterWindow window(project, std::move(shared_files));
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Datadash Open", origin, size)) {
    window.Destroy();
    if (SUCCEEDED(ole)) ::OleUninitialize();
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  window.Destroy();
  if (SUCCEEDED(ole)) ::OleUninitialize();
  return EXIT_SUCCESS;
}
