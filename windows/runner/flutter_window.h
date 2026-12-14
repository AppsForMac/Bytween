#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>
#include <vector>

#include "win32_window.h"

class TransferDock;

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  static constexpr ULONG_PTR kShareData = 0x46534631;
  static constexpr DWORD kMaxShareBytes = 128 * 1024;

  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  FlutterWindow(const flutter::DartProject& project,
                std::vector<std::string> shared_files);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<TransferDock> transfer_dock_;
  std::vector<std::string> shared_files_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> share_channel_;
  // Taskbar badge, taskbar flash and focus for incoming requests.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> attention_channel_;
  // Borderless window over the whole monitor for the media viewers.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> fullscreen_channel_;
  bool fullscreen_ = false;
  LONG_PTR saved_style_ = 0;
  WINDOWPLACEMENT saved_placement_ = {sizeof(WINDOWPLACEMENT)};

  void SetBadge(int count);
  void RequestAttention(bool critical);
  void FocusWindow();
  // Returns whether the window was full screen before.
  bool SetFullScreen(bool enable);
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
