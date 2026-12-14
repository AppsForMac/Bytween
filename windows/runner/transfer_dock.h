#ifndef RUNNER_TRANSFER_DOCK_H_
#define RUNNER_TRANSFER_DOCK_H_

#include <windows.h>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

class TransferDock {
 public:
  TransferDock(HWND owner, flutter::BinaryMessenger* messenger);
  ~TransferDock();
  void RefreshPosition();

 private:
  class DropTarget;
  void SetEnabled(bool enabled);
  void SetDragging(bool dragging);
  void Paint();
  void Tick();
  void Open(bool transfers);
  void ReceiveFiles(flutter::EncodableList files);
  LRESULT HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);
  static LRESULT CALLBACK WindowProc(HWND hwnd, UINT message, WPARAM wparam,
                                     LPARAM lparam);

  HWND owner_;
  HWND window_ = nullptr;
  DropTarget* drop_target_ = nullptr;
  bool registered_ = false;
  bool enabled_ = false;
  bool active_ = false;
  bool dragging_ = false;
  int percent_ = 0;
  int draft_count_ = 0;
  double expansion_ = 0;
  ULONGLONG collapse_at_ = 0;
  ULONGLONG last_tick_ = 0;
  UINT dpi_ = USER_DEFAULT_SCREEN_DPI;
  std::wstring status_ = L"Drop files or folders";
  std::wstring title_;
  flutter::MethodChannel<flutter::EncodableValue> channel_;
};

#endif  // RUNNER_TRANSFER_DOCK_H_
