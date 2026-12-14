#include "transfer_dock.h"

#include <ole2.h>
#include <shellapi.h>
#include <windowsx.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <utility>

#include "utils.h"

namespace {
constexpr wchar_t kClassName[] = L"DatadashTransferDock";
constexpr COLORREF kBackground = RGB(23, 26, 41);
constexpr COLORREF kAccent = RGB(163, 156, 255);
constexpr COLORREF kBorder = RGB(69, 68, 105);
constexpr COLORREF kSecondary = RGB(196, 199, 219);
constexpr UINT_PTR kAnimationTimer = 1;

template <typename T>
T Read(const flutter::EncodableMap& data, const char* name, T fallback) {
  const auto entry = data.find(flutter::EncodableValue(name));
  if (entry == data.end()) return fallback;
  const T* value = std::get_if<T>(&entry->second);
  return value ? *value : fallback;
}

std::wstring Wide(const std::string& utf8) {
  if (utf8.empty()) return {};
  const int length = MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), -1, nullptr, 0);
  if (length <= 1) return {};
  std::wstring result(static_cast<size_t>(length), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), -1, result.data(), length);
  result.pop_back();
  return result;
}

flutter::EncodableList DroppedPaths(HDROP drop) {
  const UINT count = DragQueryFileW(drop, 0xffffffff, nullptr, 0);
  flutter::EncodableList files;
  files.reserve(count);
  for (UINT i = 0; i < count; ++i) {
    const UINT length = DragQueryFileW(drop, i, nullptr, 0);
    std::wstring path(static_cast<size_t>(length) + 1, L'\0');
    if (DragQueryFileW(drop, i, path.data(), length + 1) == 0) continue;
    auto utf8 = Utf8FromUtf16(path.c_str());
    if (!utf8.empty()) files.emplace_back(std::move(utf8));
  }
  return files;
}

void Rounded(HDC dc, RECT area, int radius, COLORREF color, COLORREF border) {
  HBRUSH brush = CreateSolidBrush(color);
  HPEN pen = CreatePen(PS_SOLID, 1, border);
  HGDIOBJ old_brush = SelectObject(dc, brush);
  HGDIOBJ old_pen = SelectObject(dc, pen);
  RoundRect(dc, area.left, area.top, area.right, area.bottom, radius, radius);
  SelectObject(dc, old_pen);
  SelectObject(dc, old_brush);
  DeleteObject(pen);
  DeleteObject(brush);
}
}  // namespace

class TransferDock::DropTarget final : public IDropTarget {
 public:
  explicit DropTarget(TransferDock* dock) : dock_(dock) {}
  void Detach() { dock_ = nullptr; }

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void** object) override {
    if (!object) return E_POINTER;
    *object = nullptr;
    if (iid != IID_IUnknown && iid != IID_IDropTarget) return E_NOINTERFACE;
    *object = static_cast<IDropTarget*>(this);
    AddRef();
    return S_OK;
  }
  ULONG STDMETHODCALLTYPE AddRef() override { return ++references_; }
  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG left = --references_;
    if (left == 0) delete this;
    return left;
  }

  HRESULT STDMETHODCALLTYPE DragEnter(IDataObject* data, DWORD, POINTL,
                                      DWORD* effect) override {
    accepts_ = dock_ && data && data->QueryGetData(&format_) == S_OK;
    CopyEffect(effect);
    if (dock_) dock_->SetDragging(*effect == DROPEFFECT_COPY);
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE DragOver(DWORD, POINTL, DWORD* effect) override {
    CopyEffect(effect);
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE DragLeave() override {
    Reset();
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE Drop(IDataObject* data, DWORD, POINTL,
                                 DWORD* effect) override {
    CopyEffect(effect);
    Reset();
    STGMEDIUM medium = {};
    if (*effect != DROPEFFECT_COPY || !dock_ || !data ||
        FAILED(data->GetData(&format_, &medium))) {
      *effect = DROPEFFECT_NONE;
      return S_OK;
    }
    auto files = DroppedPaths(reinterpret_cast<HDROP>(medium.hGlobal));
    ReleaseStgMedium(&medium);
    if (files.empty()) {
      *effect = DROPEFFECT_NONE;
    } else {
      dock_->ReceiveFiles(std::move(files));
    }
    return S_OK;
  }

 private:
  void CopyEffect(DWORD* effect) const {
    *effect = accepts_ && (*effect & DROPEFFECT_COPY) != 0 ? DROPEFFECT_COPY
                                                          : DROPEFFECT_NONE;
  }
  void Reset() {
    accepts_ = false;
    if (dock_) dock_->SetDragging(false);
  }

  TransferDock* dock_;
  std::atomic<ULONG> references_{1};
  bool accepts_ = false;
  FORMATETC format_{CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
};

TransferDock::TransferDock(HWND owner, flutter::BinaryMessenger* messenger)
    : owner_(owner), channel_(messenger, "io.github.appsformac.datadash/desktop_dock",
                             &flutter::StandardMethodCodec::GetInstance()) {
  channel_.SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "setEnabled") {
      const auto* value = std::get_if<bool>(call.arguments());
      SetEnabled(value && *value);
    } else if (call.method_name() == "update") {
      const auto* data = std::get_if<flutter::EncodableMap>(call.arguments());
      if (!data) return result->Error("invalid-arguments");
      active_ = Read(*data, "active", false);
      percent_ = std::clamp(Read(*data, "percent", 0), 0, 100);
      draft_count_ = Read(*data, "draftCount", 0);
      status_ = Wide(Read(*data, "status", std::string()));
      title_ = Wide(Read(*data, "title", std::string()));
      SetEnabled(Read(*data, "enabled", true));
      if (window_) InvalidateRect(window_, nullptr, FALSE);
    } else {
      return result->NotImplemented();
    }
    result->Success();
  });
}

TransferDock::~TransferDock() {
  channel_.SetMethodCallHandler(nullptr);
  if (drop_target_) drop_target_->Detach();
  if (registered_) RevokeDragDrop(window_);
  if (drop_target_) drop_target_->Release();
  if (window_) DestroyWindow(window_);
}

void TransferDock::SetEnabled(bool enabled) {
  if (enabled == enabled_) return;
  if (enabled && !window_) {
    const HINSTANCE instance = GetModuleHandleW(nullptr);
    WNDCLASSEXW type = {};
    type.cbSize = sizeof(type);
    type.lpfnWndProc = WindowProc;
    type.hInstance = instance;
    type.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    type.lpszClassName = kClassName;
    if (!RegisterClassExW(&type) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) return;
    window_ = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TOPMOST,
                              kClassName, L"Datadash Transfer Dock", WS_POPUP,
                              0, 0, 0, 0, nullptr, nullptr, instance, this);
    if (!window_) return;
    drop_target_ = new DropTarget(this);
    registered_ = SUCCEEDED(RegisterDragDrop(window_, drop_target_));
    // Keep a Shell drop fallback if OLE registration fails.
    if (!registered_) DragAcceptFiles(window_, TRUE);
  }
  enabled_ = enabled;
  if (enabled) {
    RefreshPosition();
    ShowWindow(window_, SW_SHOWNOACTIVATE);
  } else {
    ShowWindow(window_, SW_HIDE);
    KillTimer(window_, kAnimationTimer);
    dragging_ = false;
    expansion_ = 0;
    collapse_at_ = 0;
    last_tick_ = 0;
  }
}

void TransferDock::RefreshPosition() {
  if (!enabled_ || !window_) return;
  MONITORINFO info = {};
  info.cbSize = sizeof(info);
  if (!GetMonitorInfoW(MonitorFromWindow(owner_, MONITOR_DEFAULTTOPRIMARY), &info)) return;
  dpi_ = GetDpiForWindow(owner_);
  if (!dpi_) dpi_ = USER_DEFAULT_SCREEN_DPI;
  const double eased = 1 - std::pow(1 - expansion_, 3);
  const int width = MulDiv(static_cast<int>(210 + 136 * eased), dpi_, 96);
  const int height = MulDiv(static_cast<int>(36 + 97 * eased), dpi_, 96);
  const int x = info.rcWork.left + (info.rcWork.right - info.rcWork.left - width) / 2;
  const int y = info.rcWork.top + MulDiv(5, dpi_, 96);
  const int rounded = MulDiv(32, dpi_, 96);
  HRGN region = CreateRoundRectRgn(0, 0, width + 1, height + 1, rounded, rounded);
  if (region && !SetWindowRgn(window_, region, FALSE)) DeleteObject(region);
  SetWindowPos(window_, HWND_TOPMOST, x, y, width, height, SWP_NOACTIVATE);
  InvalidateRect(window_, nullptr, FALSE);
}

void TransferDock::Tick() {
  if (!enabled_ || !window_) return;
  POINT cursor = {};
  RECT frame = {};
  const bool hovering = GetCursorPos(&cursor) && GetWindowRect(window_, &frame) &&
                        PtInRect(&frame, cursor);
  const auto now = GetTickCount64();
  if (dragging_ || hovering) collapse_at_ = now + 420;
  const bool expanded = dragging_ || hovering || now < collapse_at_;
  const double previous = expansion_;
  BOOL animations = TRUE;
  SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &animations, 0);
  const double step = animations && last_tick_ != 0
                          ? static_cast<double>(now - last_tick_) / 245
                          : 1;
  expansion_ = std::clamp(expansion_ + (expanded ? step : -step), 0.0, 1.0);
  if (expansion_ != previous) RefreshPosition();
  last_tick_ = now;
  if (expansion_ == 0 && !expanded) {
    KillTimer(window_, kAnimationTimer);
    last_tick_ = 0;
  } else {
    const bool animating = expansion_ > 0 && expansion_ < 1;
    SetTimer(window_, kAnimationTimer, animating ? 16 : 100, nullptr);
  }
}

void TransferDock::SetDragging(bool dragging) {
  dragging_ = dragging;
  if (dragging && last_tick_ == 0) last_tick_ = GetTickCount64();
  SetTimer(window_, kAnimationTimer, 16, nullptr);
  InvalidateRect(window_, nullptr, FALSE);
}

void TransferDock::Paint() {
  PAINTSTRUCT paint = {};
  HDC target = BeginPaint(window_, &paint);
  RECT area = {};
  GetClientRect(window_, &area);
  HDC dc = CreateCompatibleDC(target);
  HBITMAP bitmap = CreateCompatibleBitmap(target, area.right, area.bottom);
  HGDIOBJ old_bitmap = SelectObject(dc, bitmap);
  const auto px = [this](int value) { return MulDiv(value, dpi_, 96); };

  HBRUSH fill = CreateSolidBrush(kBackground);
  FillRect(dc, &area, fill);
  DeleteObject(fill);
  Rounded(dc, area, px(32), kBackground, dragging_ ? kAccent : kBorder);
  SetBkMode(dc, TRANSPARENT);

  const auto text = [dc, &px](const std::wstring& value, RECT frame,
                              COLORREF color, int size, LONG weight, UINT flags) {
    HFONT font = CreateFontW(-px(size), 0, 0, 0, weight, FALSE, FALSE, FALSE,
                             DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
                             CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
    HGDIOBJ old_font = SelectObject(dc, font);
    SetTextColor(dc, color);
    DrawTextW(dc, value.c_str(), -1, &frame,
              flags | DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX);
    SelectObject(dc, old_font);
    DeleteObject(font);
  };

  const std::wstring heading = active_ ? status_ + L"   " + std::to_wstring(percent_) + L"%"
                                      : L"Datadash  \u00B7  Drop here";
  text(heading, {px(12), 0, area.right - px(12), px(34)}, RGB(255, 255, 255),
       13, FW_SEMIBOLD, DT_CENTER);
  if (area.bottom >= px(65)) {
    text(title_.empty() ? status_ : title_,
         {px(16), px(43), area.right - px(16), px(62)}, kSecondary, 12,
         FW_MEDIUM, DT_LEFT);
  }
  if (active_ || dragging_) {
    const int width = std::max(0, static_cast<int>(area.right) - px(32));
    const bool compact = area.bottom < px(85);
    const int y = px(compact ? 29 : 72);
    const int height = px(compact ? 2 : 4);
    const int left = px(16);
    Rounded(dc, {left, y, left + width, y + height}, px(4), kBorder, kBorder);
    const int filled = dragging_ ? width : width * percent_ / 100;
    if (filled > 0) Rounded(dc, {left, y, left + filled, y + height}, px(4), kAccent, kAccent);
  }
  if (area.bottom >= px(120)) {
    const int mid = area.right / 2;
    const RECT draft{px(16), px(89), mid - px(4), px(117)};
    const RECT transfers{mid + px(4), px(89), area.right - px(16), px(117)};
    Rounded(dc, draft, px(12), kBackground, kBorder);
    Rounded(dc, transfers, px(12), kBackground, kBorder);
    text(draft_count_ == 0 ? L"Open Send" : L"Edit draft (" + std::to_wstring(draft_count_) + L")",
         draft, kSecondary, 12, FW_MEDIUM, DT_CENTER);
    text(L"Transfers", transfers, kSecondary, 12, FW_MEDIUM, DT_CENTER);
  }
  BitBlt(target, 0, 0, area.right, area.bottom, dc, 0, 0, SRCCOPY);
  SelectObject(dc, old_bitmap);
  DeleteObject(bitmap);
  DeleteDC(dc);
  EndPaint(window_, &paint);
}

void TransferDock::ReceiveFiles(flutter::EncodableList files) {
  if (!files.empty()) {
    channel_.InvokeMethod("dropFiles", std::make_unique<flutter::EncodableValue>(std::move(files)));
  }
}

void TransferDock::Open(bool transfers) {
  channel_.InvokeMethod(transfers ? "openTransfers" : "openDraft", nullptr);
  if (IsIconic(owner_)) ShowWindow(owner_, SW_RESTORE);
  SetForegroundWindow(owner_);
}

LRESULT CALLBACK TransferDock::WindowProc(HWND hwnd, UINT message, WPARAM wparam,
                                          LPARAM lparam) {
  if (message == WM_NCCREATE) {
    const auto* create = reinterpret_cast<const CREATESTRUCTW*>(lparam);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(create->lpCreateParams));
  }
  auto* dock = reinterpret_cast<TransferDock*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  if (dock && dock->window_ == hwnd) return dock->HandleMessage(message, wparam, lparam);
  return DefWindowProcW(hwnd, message, wparam, lparam);
}

LRESULT TransferDock::HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) {
  switch (message) {
    case WM_PAINT:
      Paint();
      return 0;
    case WM_ERASEBKGND:
      return 1;
    case WM_MOUSEACTIVATE:
      return MA_NOACTIVATE;
    case WM_MOUSEMOVE:
      if (last_tick_ == 0) {
        last_tick_ = GetTickCount64();
        SetTimer(window_, kAnimationTimer, 16, nullptr);
      }
      return 0;
    case WM_TIMER:
      Tick();
      return 0;
    case WM_DISPLAYCHANGE:
    case WM_SETTINGCHANGE:
      RefreshPosition();
      return 0;
    case WM_LBUTTONUP: {
      RECT frame = {};
      GetClientRect(window_, &frame);
      const int y = GET_Y_LPARAM(lparam);
      const bool actions = y >= MulDiv(89, dpi_, 96) && y <= MulDiv(117, dpi_, 96);
      Open(actions ? GET_X_LPARAM(lparam) >= frame.right / 2 : active_);
      return 0;
    }
    case WM_DROPFILES: {
      const auto drop = reinterpret_cast<HDROP>(wparam);
      auto files = DroppedPaths(drop);
      DragFinish(drop);
      ReceiveFiles(std::move(files));
      return 0;
    }
  }
  return DefWindowProcW(window_, message, wparam, lparam);
}
