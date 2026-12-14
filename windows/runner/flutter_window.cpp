#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <shobjidl.h>
#include <cstring>
#include <optional>
#include <utility>
#include <variant>

#include "flutter/generated_plugin_registrant.h"
#include "transfer_dock.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             std::vector<std::string> shared_files)
    : project_(project), shared_files_(std::move(shared_files)) {}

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
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  transfer_dock_ = std::make_unique<TransferDock>(
      GetHandle(), flutter_controller_->engine()->messenger());
  share_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "io.github.appsformac.datadash/files",
      &flutter::StandardMethodCodec::GetInstance());
  share_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() != "takeSharedItems") {
      result->NotImplemented();
      return;
    }
    if (shared_files_.empty()) {
      result->Success();
      return;
    }
    flutter::EncodableList paths;
    for (auto& path : shared_files_) paths.emplace_back(std::move(path));
    shared_files_.clear();
    result->Success(flutter::EncodableValue(flutter::EncodableMap{
        {flutter::EncodableValue("paths"), flutter::EncodableValue(std::move(paths))},
    }));
  });
  attention_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "io.github.appsformac.datadash/attention",
      &flutter::StandardMethodCodec::GetInstance());
  attention_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    const auto* arguments = call.arguments();
    if (call.method_name() == "setBadge") {
      int count = 0;
      if (arguments) {
        if (const auto* value = std::get_if<int32_t>(arguments)) count = *value;
        if (const auto* value = std::get_if<int64_t>(arguments)) count = static_cast<int>(*value);
      }
      SetBadge(count);
      result->Success();
    } else if (call.method_name() == "requestAttention") {
      bool critical = false;
      if (arguments) {
        if (const auto* value = std::get_if<bool>(arguments)) critical = *value;
      }
      RequestAttention(critical);
      result->Success();
    } else if (call.method_name() == "focus") {
      FocusWindow();
      result->Success();
    } else {
      result->NotImplemented();
    }
  });
  fullscreen_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "io.github.appsformac.datadash/fullscreen",
      &flutter::StandardMethodCodec::GetInstance());
  fullscreen_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() != "set") {
      result->NotImplemented();
      return;
    }
    bool enable = false;
    if (const auto* arguments = call.arguments()) {
      if (const auto* value = std::get_if<bool>(arguments)) enable = *value;
    }
    result->Success(flutter::EncodableValue(SetFullScreen(enable)));
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  transfer_dock_.reset();
  share_channel_.reset();
  attention_channel_.reset();
  fullscreen_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::SetBadge(int count) {
  HWND window = GetHandle();
  if (!window) return;
  if (count <= 0) {
    FLASHWINFO flash = {};
    flash.cbSize = sizeof(FLASHWINFO);
    flash.hwnd = window;
    flash.dwFlags = FLASHW_STOP;
    FlashWindowEx(&flash);
  }
  ITaskbarList3* taskbar = nullptr;
  if (FAILED(CoCreateInstance(CLSID_TaskbarList, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(&taskbar))) ||
      !taskbar) {
    return;
  }
  if (SUCCEEDED(taskbar->HrInit())) {
    HICON icon = count > 0 ? LoadIcon(nullptr, IDI_INFORMATION) : nullptr;
    taskbar->SetOverlayIcon(window, icon,
                            count > 0 ? L"Incoming transfer" : L"");
  }
  taskbar->Release();
}

void FlutterWindow::RequestAttention(bool critical) {
  HWND window = GetHandle();
  if (!window || GetForegroundWindow() == window) return;
  FLASHWINFO flash = {};
  flash.cbSize = sizeof(FLASHWINFO);
  flash.hwnd = window;
  flash.dwFlags = critical ? static_cast<DWORD>(FLASHW_ALL | FLASHW_TIMERNOFG)
                           : static_cast<DWORD>(FLASHW_TRAY);
  flash.uCount = critical ? 0 : 3;
  FlashWindowEx(&flash);
}

void FlutterWindow::FocusWindow() {
  HWND window = GetHandle();
  if (!window) return;
  if (IsIconic(window)) ShowWindow(window, SW_RESTORE);
  SetForegroundWindow(window);
}

bool FlutterWindow::SetFullScreen(bool enable) {
  HWND window = GetHandle();
  const bool was = fullscreen_;
  if (!window || enable == fullscreen_) return was;
  if (enable) {
    MONITORINFO monitor = {};
    monitor.cbSize = sizeof(MONITORINFO);
    saved_placement_.length = sizeof(WINDOWPLACEMENT);
    if (!GetWindowPlacement(window, &saved_placement_) ||
        !GetMonitorInfo(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST),
                        &monitor)) {
      return was;
    }
    saved_style_ = GetWindowLongPtr(window, GWL_STYLE);
    SetWindowLongPtr(window, GWL_STYLE, saved_style_ & ~WS_OVERLAPPEDWINDOW);
    const RECT& r = monitor.rcMonitor;
    SetWindowPos(window, HWND_TOP, r.left, r.top, r.right - r.left,
                 r.bottom - r.top, SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
  } else {
    SetWindowLongPtr(window, GWL_STYLE, saved_style_);
    SetWindowPlacement(window, &saved_placement_);
    SetWindowPos(window, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                     SWP_FRAMECHANGED);
  }
  fullscreen_ = enable;
  return was;
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_COPYDATA) {
    const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
    if (!data || data->dwData != kShareData || data->cbData == 0 ||
        data->cbData > kMaxShareBytes || !data->lpData || !share_channel_) {
      return FALSE;
    }
    const auto* first = static_cast<const char*>(data->lpData);
    const auto* end = first + data->cbData;
    if (end[-1] != '\0') return FALSE;
    while (first != end) {
      const auto* last = static_cast<const char*>(std::memchr(first, '\0', end - first));
      if (first != last) shared_files_.emplace_back(first, last);
      first = last + 1;
    }
    share_channel_->InvokeMethod("shareAvailable", nullptr);
    return TRUE;
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_MOVE:
    case WM_DPICHANGED:
      if (transfer_dock_) transfer_dock_->RefreshPosition();
      break;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
