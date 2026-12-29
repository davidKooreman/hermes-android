#include "desktop_os.h"

#include <dwmapi.h>
#include <flutter_windows.h>
#include <shellapi.h>
#include <windowsx.h>
#include <wtsapi32.h>

#include <flutter/flutter_engine.h>
#include <flutter/standard_method_codec.h>

#include <string>
#include <variant>

#include "resource.h"
#include "screen_capture.h"

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
using ares::desktop::PanelMode;

constexpr UINT kCheckBlur = WM_APP + 0x45;
constexpr UINT_PTR kStartupTimer = 0xA7E7;
constexpr wchar_t kSettings[] = L"Software\\Ares";
// DWMWA_WINDOW_CORNER_PREFERENCE on SDKs predating Windows 11.
constexpr DWORD kCornerPreference = 33;

constexpr UINT kTrayCallback = WM_APP + 0x41;
constexpr UINT kCapturePicked = WM_APP + 0x42;
constexpr UINT kCaptureDone = WM_APP + 0x43;
constexpr UINT kTrayIconId = 1;

const EncodableValue* Field(const EncodableMap& map, const char* key) {
  auto it = map.find(EncodableValue(key));
  return it == map.end() ? nullptr : &it->second;
}

bool BoolField(const EncodableMap& map, const char* key) {
  const auto* value = Field(map, key);
  const auto* flag = value ? std::get_if<bool>(value) : nullptr;
  return flag && *flag;
}

double Dimension(const EncodableMap& map, const char* key) {
  const auto* value = Field(map, key);
  if (value) {
    if (auto n = std::get_if<double>(value)) return *n;
    if (auto n = std::get_if<int32_t>(value)) return *n;
    if (auto n = std::get_if<int64_t>(value)) return static_cast<double>(*n);
  }
  return 0;
}

std::string StringField(const EncodableMap& map, const char* key) {
  const auto* value = Field(map, key);
  const auto* text = value ? std::get_if<std::string>(value) : nullptr;
  return text ? *text : std::string();
}

std::wstring Wide(const std::u16string& text) {
  return std::wstring(text.begin(), text.end());
}

std::wstring WideFromUtf8(const std::string& text) {
  if (text.empty()) return std::wstring();
  const int size = static_cast<int>(text.size());
  const int length = ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                           text.c_str(), size, nullptr, 0);
  if (length <= 0) return std::wstring();
  std::wstring wide(static_cast<size_t>(length), L'\0');
  ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.c_str(), size,
                        wide.data(), length);
  return wide;
}

}  // namespace

DesktopOs::DesktopOs(HWND window, HWND view, flutter::FlutterEngine* engine)
    : window_(window),
      view_(view),
      taskbar_created_(::RegisterWindowMessageW(L"TaskbarCreated")) {
  DWORD start = 0;
  DWORD size = sizeof(start);
  if (::RegGetValueW(HKEY_CURRENT_USER, kSettings, L"StartInPanel",
                     RRF_RT_REG_DWORD, nullptr, &start, &size) == ERROR_SUCCESS &&
      start != 0) {
    startup_pending_ = ::SetTimer(window_, kStartupTimer, 20000, nullptr) != 0;
    skip_first_show_ = startup_pending_;
  }
  shell_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      engine->messenger(), "com.hermesagent.ares/shell",
      &flutter::StandardMethodCodec::GetInstance());
  shell_->SetMethodCallHandler([this](const auto& call, auto result) {
    HandleShell(call, std::move(result));
  });
  hotkey_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      engine->messenger(), "com.hermesagent.ares/hotkey",
      &flutter::StandardMethodCodec::GetInstance());
  hotkey_->SetMethodCallHandler([this](const auto& call, auto result) {
    HandleHotkey(call, std::move(result));
  });
  power_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      engine->messenger(), "com.hermesagent.ares/power",
      &flutter::StandardMethodCodec::GetInstance());
  power_->SetMethodCallHandler([this](const auto& call, auto result) {
    HandlePower(call, std::move(result));
  });
  capture_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      engine->messenger(), "com.hermesagent.ares/capture",
      &flutter::StandardMethodCodec::GetInstance());
  capture_->SetMethodCallHandler([this](const auto& call, auto result) {
    HandleCapture(call, std::move(result));
  });
  // Lock/unlock arrive as WM_WTSSESSION_CHANGE; suspend/resume as
  // WM_POWERBROADCAST, which every top-level window receives.
  session_notifications_ =
      ::WTSRegisterSessionNotification(window_, NOTIFY_FOR_THIS_SESSION) !=
      FALSE;
}

DesktopOs::~DesktopOs() {
  CancelStartup();
  // Exit releases the hotkey even if Dart never got to unregister it.
  UnregisterHotkey();
  tray_wanted_ = false;
  StopTrayRetry();
  RemoveTray();
  if (session_notifications_) ::WTSUnRegisterSessionNotification(window_);
  if (awake_.Any()) ::SetThreadExecutionState(ES_CONTINUOUS);
  if (capture_result_) capture_result_->Error("cancelled", "window closed");
  if (capture_) capture_->SetMethodCallHandler(nullptr);
  if (power_) power_->SetMethodCallHandler(nullptr);
  if (hotkey_) hotkey_->SetMethodCallHandler(nullptr);
  if (shell_) shell_->SetMethodCallHandler(nullptr);
  if (tray_icon_) ::DestroyIcon(tray_icon_);
}

void DesktopOs::HandleShell(
    const flutter::MethodCall<EncodableValue>& call, Result result) {
  const std::string& method = call.method_name();
  if (method == "isPanelSupported") {
    result->Success(EncodableValue(true));
    return;
  }
  if (method == "setPanel") {
    const auto* args = std::get_if<EncodableMap>(call.arguments());
    result->Success(EncodableValue(args && SetPanel(*args)));
    return;
  }
  if (method == "showPanel" || method == "hidePanel" ||
      method == "togglePanel") {
    if (mode_ == PanelMode::kPanel) {
      if (method == "showPanel") ShowMain();
      if (method == "hidePanel") DismissPanel();
      if (method == "togglePanel") TogglePanel();
    }
    result->Success();
    return;
  }
  if (method == "showWindow") {
    ShowMain();
    result->Success();
    return;
  }
  if (method == "quit") {
    quitting_ = true;
    CancelStartup();
    // Closing from inside a channel callback would destroy the engine that
    // is dispatching it; post the close instead. Close-to-tray is off now.
    close_to_tray_ = false;
    tray_wanted_ = false;
    StopTrayRetry();
    RemoveTray();
    ::PostMessageW(window_, WM_CLOSE, 0, 0);
    result->Success();
    return;
  }
  if (method == "isTraySupported") {
    result->Success(EncodableValue(true));
    return;
  }
  if (method == "allowForeground") {
    // Quick entry started as this child process: only it may take the
    // foreground (never ASFW_ANY). The primary holds the right just after
    // the hotkey press or the tray menu choice that opened it.
    const auto* args = std::get_if<EncodableMap>(call.arguments());
    const auto* value = args ? Field(*args, "pid") : nullptr;
    long long pid = 0;
    if (value) {
      // (Not "small": rpcndr.h defines it as a macro for char.)
      if (const auto* as_int32 = std::get_if<int32_t>(value)) pid = *as_int32;
      if (const auto* as_int64 = std::get_if<int64_t>(value)) pid = *as_int64;
    }
    const bool allowed =
        ares::desktop::ValidForegroundPid(pid) &&
        ::AllowSetForegroundWindow(static_cast<DWORD>(pid)) != FALSE;
    result->Success(EncodableValue(allowed));
    return;
  }
  if (method != "setTray") {
    result->NotImplemented();
    return;
  }
  const auto* args = std::get_if<EncodableMap>(call.arguments());
  if (!args) {
    result->Error("bad-args", "setTray expects a map");
    return;
  }
  if (!BoolField(*args, "enabled")) {
    close_to_tray_ = false;
    tray_wanted_ = false;
    StopTrayRetry();
    RemoveTray();
    tray_reported_ = false;
    result->Success(EncodableValue(false));
    return;
  }
  std::vector<ares::desktop::TrayItem> items;
  const auto* list_value = Field(*args, "items");
  const auto* list = list_value ? std::get_if<EncodableList>(list_value) : nullptr;
  if (list) {
    for (const auto& entry : *list) {
      const auto* map = std::get_if<EncodableMap>(&entry);
      if (!map || items.size() >= ares::desktop::kTrayMaxItems) continue;
      ares::desktop::TrayItem item;
      item.id = StringField(*map, "id");
      item.label = ares::desktop::MenuTextFromUtf8(
          StringField(*map, "label"), ares::desktop::kTrayLabelUnits);
      if (!ares::desktop::ValidTrayItemId(item.id) || item.label.empty()) {
        continue;
      }
      item.checked = BoolField(*map, "checked");
      item.separator_before = BoolField(*map, "separatorBefore");
      items.push_back(std::move(item));
    }
  }
  items_ = std::move(items);
  tooltip_ = ares::desktop::MenuTextFromUtf8(StringField(*args, "tooltip"),
                                             ares::desktop::kTrayTipUnits);
  if (tooltip_.empty()) tooltip_ = u"Ares";
  tray_wanted_ = true;
  // Applies only while the icon is installed (WM_CLOSE checks both), so a
  // retry that installs it later also brings close-to-tray back.
  close_to_tray_ = BoolField(*args, "closeToTray");
  const bool shown = InstallTray();
  if (shown) {
    StopTrayRetry();
  } else if (!tray_retry_pending_) {
    // Explorer may still be starting (sign-in): retry on a short backoff,
    // and on TaskbarCreated. Dart hears onTrayStatus when it works.
    tray_retry_attempt_ = 0;
    ScheduleTrayRetry();
  }
  tray_reported_ = shown;
  result->Success(EncodableValue(shown));
}

void DesktopOs::HandleHotkey(
    const flutter::MethodCall<EncodableValue>& call, Result result) {
  const std::string& method = call.method_name();
  if (method == "isSupported") {
    // RegisterHotKey works in every interactive Windows session.
    result->Success(EncodableValue(true));
    return;
  }
  if (method == "unregister") {
    UnregisterHotkey();
    result->Success();
    return;
  }
  if (method != "register") {
    result->NotImplemented();
    return;
  }
  const auto* args = std::get_if<EncodableMap>(call.arguments());
  if (!args) {
    result->Error("bad-args", "register expects a map");
    return;
  }
  const auto request = ares::desktop::HotkeyFor(
      StringField(*args, "key"), BoolField(*args, "meta"),
      BoolField(*args, "ctrl"), BoolField(*args, "alt"),
      BoolField(*args, "shift"));
  if (!request) {
    result->Success(EncodableValue("invalid"));
    return;
  }
  UnregisterHotkey();
  if (::RegisterHotKey(window_, ares::desktop::kHotkeyId, request->modifiers,
                       request->vk)) {
    hotkey_registered_ = true;
    result->Success(EncodableValue("registered"));
    return;
  }
  const DWORD error = ::GetLastError();
  result->Success(EncodableValue(
      error == ERROR_HOTKEY_ALREADY_REGISTERED ? "conflict" : "unsupported"));
}

void DesktopOs::HandlePower(
    const flutter::MethodCall<EncodableValue>& call, Result result) {
  const std::string& method = call.method_name();
  if (method == "isSupported") {
    result->Success(EncodableValue(true));
    return;
  }
  if (method != "setAwake") {
    result->NotImplemented();
    return;
  }
  const auto* args = std::get_if<EncodableMap>(call.arguments());
  const std::string owner = args ? StringField(*args, "owner") : std::string();
  if (owner.empty() || owner.size() > 128) {
    result->Error("bad-args", "setAwake expects {owner, enabled}");
    return;
  }
  if (awake_.Set(owner, BoolField(*args, "enabled"))) {
    // Keeps the system (not the display) awake while any owner asks.
    ::SetThreadExecutionState(awake_.Any()
                                  ? (ES_CONTINUOUS | ES_SYSTEM_REQUIRED)
                                  : ES_CONTINUOUS);
  }
  result->Success();
}

void DesktopOs::HandleCapture(
    const flutter::MethodCall<EncodableValue>& call, Result result) {
  const std::string& method = call.method_name();
  if (method == "status" || method == "requestPermission") {
    // The Graphics Capture picker is the consent for each capture.
    result->Success(EncodableValue(EncodableMap{
        {EncodableValue("supported"),
         EncodableValue(ares::capture::Supported())},
        {EncodableValue("permission"), EncodableValue("not-required")},
    }));
    return;
  }
  if (method == "openSettings") {
    result->Success(EncodableValue(false));
    return;
  }
  if (method != "capture") {
    result->NotImplemented();
    return;
  }
  const auto* args = std::get_if<EncodableMap>(call.arguments());
  const std::wstring directory =
      WideFromUtf8(args ? StringField(*args, "directory") : std::string());
  const DWORD attributes =
      directory.empty() ? INVALID_FILE_ATTRIBUTES
                        : ::GetFileAttributesW(directory.c_str());
  if (attributes == INVALID_FILE_ATTRIBUTES ||
      !(attributes & FILE_ATTRIBUTE_DIRECTORY)) {
    result->Error("bad-args", "capture expects {directory}");
    return;
  }
  if (!ares::capture::Supported()) {
    result->Error("unsupported", "Windows Graphics Capture is unavailable");
    return;
  }
  if (capture_result_) {
    result->Error("failed", "busy");
    return;
  }
  capture_result_ = std::move(result);
  capture_directory_ = directory;
  if (!ares::capture::Pick(window_, kCapturePicked)) {
    FinishCapture(std::string(), "failed");
  }
}

void DesktopOs::FinishCapture(const std::string& path,
                              const std::string& error) {
  Result result = std::move(capture_result_);
  capture_result_ = nullptr;
  capture_directory_.clear();
  if (!result) return;
  if (!error.empty()) {
    result->Error(error, error);
  } else {
    result->Success(EncodableValue(path));
  }
}

void DesktopOs::UnregisterHotkey() {
  if (!hotkey_registered_) return;
  ::UnregisterHotKey(window_, ares::desktop::kHotkeyId);
  hotkey_registered_ = false;
}

bool DesktopOs::InstallTray() {
  if (!tray_icon_) {
    tray_icon_ = static_cast<HICON>(::LoadImageW(
        ::GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
        ::GetSystemMetrics(SM_CXSMICON), ::GetSystemMetrics(SM_CYSMICON), 0));
  }
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window_;
  data.uID = kTrayIconId;
  data.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP;
  data.uCallbackMessage = kTrayCallback;
  data.hIcon = tray_icon_;
  const std::wstring tip = Wide(tooltip_);
  ::wcsncpy_s(data.szTip, tip.c_str(), _TRUNCATE);
  if (tray_installed_) {
    tray_installed_ = ::Shell_NotifyIconW(NIM_MODIFY, &data) != FALSE;
    if (tray_installed_) return true;
  }
  if (!::Shell_NotifyIconW(NIM_ADD, &data)) return false;
  data.uVersion = NOTIFYICON_VERSION_4;
  ::Shell_NotifyIconW(NIM_SETVERSION, &data);
  tray_installed_ = true;
  return true;
}

void DesktopOs::ScheduleTrayRetry() {
  const unsigned delay = ares::desktop::TrayRetryDelayMs(tray_retry_attempt_);
  if (delay == 0) {
    // The timer gives up; TaskbarCreated still re-adds the icon.
    tray_retry_pending_ = false;
    return;
  }
  ++tray_retry_attempt_;
  tray_retry_pending_ =
      ::SetTimer(window_, ares::desktop::kTrayRetryTimerId, delay, nullptr) !=
      0;
}

void DesktopOs::StopTrayRetry() {
  if (tray_retry_pending_) {
    ::KillTimer(window_, ares::desktop::kTrayRetryTimerId);
  }
  tray_retry_pending_ = false;
  tray_retry_attempt_ = 0;
}

void DesktopOs::RetryTray() {
  if (!tray_wanted_) {
    StopTrayRetry();
    return;
  }
  if (InstallTray()) {
    StopTrayRetry();
    ReportTrayStatus();
    return;
  }
  // An icon Dart was told is shown is gone (Explorer restarted and the
  // re-add failed): say so, and keep trying.
  ReportTrayStatus();
  ScheduleTrayRetry();
}

// The icon appeared (or went away) after setTray answered: tell Dart.
void DesktopOs::ReportTrayStatus() {
  const bool shown = tray_wanted_ && tray_installed_;
  if (shown == tray_reported_ || !shell_) return;
  tray_reported_ = shown;
  shell_->InvokeMethod("onTrayStatus", std::make_unique<EncodableValue>(shown));
}

void DesktopOs::RemoveTray() {
  if (!tray_installed_) return;
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window_;
  data.uID = kTrayIconId;
  ::Shell_NotifyIconW(NIM_DELETE, &data);
  tray_installed_ = false;
}

void DesktopOs::CancelStartup() {
  if (startup_pending_) ::KillTimer(window_, kStartupTimer);
  startup_pending_ = false;
}

bool DesktopOs::SetPanel(const EncodableMap& args) {
  const auto next = ares::desktop::ParsePanelMode(StringField(args, "mode"));
  if (!next) return false;
  const bool entering = *next == PanelMode::kPanel && mode_ != *next;
  if (entering && !restore_pending_) {
    normal_.length = sizeof(normal_);
    if (!::GetWindowPlacement(window_, &normal_)) return false;
    style_ = ::GetWindowLongPtrW(window_, GWL_STYLE);
    ex_style_ = ::GetWindowLongPtrW(window_, GWL_EXSTYLE);
  }
  CancelStartup();
  const DWORD start = *next == PanelMode::kOff ? 0u : 1u;
  ::RegSetKeyValueW(HKEY_CURRENT_USER, kSettings, L"StartInPanel", REG_DWORD,
                    &start, sizeof(start));
  pinned_ = BoolField(args, "pinned");
  width_ = Dimension(args, "width");
  height_ = Dimension(args, "height");
  const bool leaving = mode_ == PanelMode::kPanel && mode_ != *next;
  if (leaving) HidePanel();
  mode_ = *next;
  if (entering || leaving) {
    blur_ms_.reset();
    ::ShowWindow(window_, SW_HIDE);
    // WS_VISIBLE must follow Dart's explicit show, not the saved frame.
    const LONG_PTR frame = entering ? static_cast<LONG_PTR>(WS_POPUP) |
                                         WS_CLIPCHILDREN | WS_CLIPSIBLINGS
                                   : style_ & ~static_cast<LONG_PTR>(WS_VISIBLE);
    const LONG_PTR extended = entering
        ? (ex_style_ & ~static_cast<LONG_PTR>(WS_EX_APPWINDOW)) | WS_EX_TOOLWINDOW
        : ex_style_;
    ::SetWindowLongPtrW(window_, GWL_STYLE, frame);
    ::SetWindowLongPtrW(window_, GWL_EXSTYLE, extended);
    const DWORD corners = entering ? 2u : 0u;
    ::DwmSetWindowAttribute(window_, kCornerPreference, &corners, sizeof(corners));
    const bool above = entering || (ex_style_ & WS_EX_TOPMOST) != 0;
    // The frame and the size change together: a title bar put around the
    // message box first would squeeze Flutter into what is left for a frame.
    const RECT& normal = normal_.rcNormalPosition;
    ::SetWindowPos(window_, above ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0,
                   normal.right - normal.left, normal.bottom - normal.top,
                   SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOACTIVATE |
                       (leaving ? 0u : SWP_NOSIZE));
    if (leaving) {
      restore_pending_ = true;
      WINDOWPLACEMENT hidden = normal_;
      hidden.showCmd = SW_HIDE;
      ::SetWindowPlacement(window_, &hidden);
    }
  }
  if (mode_ == PanelMode::kPanel) {
    skip_first_show_ = true;
    PlacePanel(0, !entering);
  } else if (mode_ == PanelMode::kWindow) {
    ShowMain();
  }
  return true;
}

void DesktopOs::PlacePanel(UINT dpi, bool resize_only) {
  if (placing_) return;  // SetWindowPos can synchronously change DPI.
  NOTIFYICONIDENTIFIER id{};
  id.cbSize = sizeof(id);
  id.hWnd = window_;
  id.uID = kTrayIconId;
  RECT icon{};
  HMONITOR monitor = nullptr;
  // The overflow flyout may have closed between showing and growing.
  if (!resize_only) {
    anchor_.reset();
    if (tray_installed_ && SUCCEEDED(::Shell_NotifyIconGetRect(&id, &icon)) &&
        !::IsRectEmpty(&icon)) {
      anchor_ = ares::desktop::PanelRect{
          static_cast<int>(icon.left), static_cast<int>(icon.top),
          static_cast<int>(icon.right - icon.left),
          static_cast<int>(icon.bottom - icon.top)};
    }
  }
  if (anchor_) {
    const POINT centre{anchor_->x + anchor_->width / 2,
                       anchor_->y + anchor_->height / 2};
    monitor = ::MonitorFromPoint(centre, MONITOR_DEFAULTTONULL);
    if (!monitor) anchor_.reset();
  }
  if (!monitor) monitor = ::MonitorFromPoint(POINT{}, MONITOR_DEFAULTTOPRIMARY);
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (!::GetMonitorInfoW(monitor, &info)) return;
  const RECT& work = info.rcWork;
  if (!dpi) dpi = FlutterDesktopGetDpiForMonitor(monitor);
  const auto rect = ares::desktop::PlacePanel(
      {static_cast<int>(work.left), static_cast<int>(work.top),
       static_cast<int>(work.right - work.left),
       static_cast<int>(work.bottom - work.top)},
      anchor_, width_, height_, dpi / 96.0);
  placing_ = true;
  ::SetWindowPos(window_, HWND_TOPMOST, rect.x, rect.y, rect.width, rect.height,
                 SWP_NOACTIVATE);
  placing_ = false;
}

void DesktopOs::PanelVisible(bool visible) {
  if (panel_visible_ == visible) return;
  panel_visible_ = visible;
  shell_->InvokeMethod("onPanelVisible", std::make_unique<EncodableValue>(visible));
}

void DesktopOs::HidePanel() {
  PanelVisible(false);
  ::ShowWindow(window_, SW_HIDE);
}

// Closed by hand rather than by a click elsewhere.
void DesktopOs::DismissPanel() {
  PanelVisible(false);
  ReturnFocus();
  HidePanel();
}

// The icon click made the taskbar or the tray overflow the previous window,
// and hiding would leave the keyboard there: give it to the app beneath.
void DesktopOs::ReturnFocus() {
  if (::GetForegroundWindow() != window_) return;
  for (HWND next = ::GetWindow(window_, GW_HWNDFIRST); next;
       next = ::GetWindow(next, GW_HWNDNEXT)) {
    if (next == window_) continue;
    DWORD cloaked = 0;
    ::DwmGetWindowAttribute(next, DWMWA_CLOAKED, &cloaked, sizeof(cloaked));
    const LONG_PTR style = ::GetWindowLongPtrW(next, GWL_EXSTYLE);
    if (ares::desktop::TakesFocusBack(
            ::IsWindowVisible(next) != FALSE, ::IsIconic(next) != FALSE,
            cloaked != 0, (style & WS_EX_TOOLWINDOW) != 0,
            (style & WS_EX_NOACTIVATE) != 0)) {
      ::SetForegroundWindow(next);
      return;
    }
  }
}

void DesktopOs::TogglePanel() {
  if (ares::desktop::SuppressToggle(blur_ms_, ::GetTickCount64())) return;
  if (panel_visible_) DismissPanel();
  else ShowMain();
}

void DesktopOs::CheckBlur(HWND next) {
  DWORD pid = 0;
  if (!next || !::GetWindowThreadProcessId(next, &pid)) return;
  if (ares::desktop::HideOnBlur(mode_, panel_visible_, pinned_,
                                menu_open_ || pid == ::GetCurrentProcessId())) {
    blur_ms_ = ::GetTickCount64();
    HidePanel();
  }
}

void DesktopOs::ShowMain() {
  CancelStartup();
  skip_first_show_ = true;
  const bool panel = mode_ == PanelMode::kPanel;
  if (panel) PlacePanel();
  if (!panel && restore_pending_) {
    restore_pending_ = false;
    ::SetWindowPlacement(window_, &normal_);
  }
  if (!::IsWindowVisible(window_)) ::ShowWindow(window_, SW_SHOW);
  if (::IsIconic(window_)) ::ShowWindow(window_, SW_RESTORE);
  ::SetForegroundWindow(window_);
  if (panel) {
    blur_ms_.reset();
    PanelVisible(::IsWindowVisible(window_) != FALSE);
    ::SetFocus(view_);
  }
}

void DesktopOs::ShowMenu(int x, int y) {
  if (menu_open_ || items_.empty()) return;
  // The menu loop below pumps messages, so a setTray can replace items_
  // while it is open. The chosen command maps back through this snapshot of
  // what was shown, never through the newer list.
  const std::vector<ares::desktop::TrayItem> shown = items_;
  HMENU menu = ::CreatePopupMenu();
  if (!menu) return;
  for (size_t i = 0; i < shown.size(); ++i) {
    const auto& item = shown[i];
    if (item.separator_before && i > 0) {
      ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    }
    const std::wstring label = Wide(item.label);
    ::AppendMenuW(menu, MF_STRING | (item.checked ? MF_CHECKED : MF_UNCHECKED),
                  static_cast<UINT_PTR>(ares::desktop::kTrayFirstCommand + i),
                  label.c_str());
  }
  // The menu closes on an outside click only if the owner is foreground.
  menu_open_ = true;
  ::SetForegroundWindow(window_);
  const UINT align = ::GetSystemMetrics(SM_MENUDROPALIGNMENT)
                         ? TPM_RIGHTALIGN
                         : TPM_LEFTALIGN;
  const BOOL command = ::TrackPopupMenuEx(
      menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON | align, x, y,
      window_, nullptr);
  menu_open_ = false;
  ::PostMessageW(window_, WM_NULL, 0, 0);
  ::DestroyMenu(menu);
  const auto index = ares::desktop::TrayIndexForCommand(
      static_cast<unsigned>(command), shown.size());
  if (index && shell_) {
    // A quick-entry window this starts gets the foreground through
    // allowForeground with its own pid, once Dart has started it.
    shell_->InvokeMethod(
        "onTrayAction", std::make_unique<EncodableValue>(shown[*index].id));
  }
}

std::optional<LRESULT> DesktopOs::HandleMessage(HWND, UINT message,
                                                WPARAM wparam, LPARAM lparam) {
  if (message == kShowMain) {
    ShowMain();
    return 0;
  }
  if (message == WM_TIMER && wparam == kStartupTimer) {
    if (startup_pending_) ShowMain();
    return 0;
  }
  if (message == kCheckBlur) {
    CheckBlur(::GetForegroundWindow());
    return 0;
  }
  if (mode_ == PanelMode::kPanel) {
    if (message == WM_SHOWWINDOW) PanelVisible(wparam != 0);
    if (message == WM_DPICHANGED) {
      PlacePanel(LOWORD(wparam));
      return 0;
    }
    if (message == WM_ACTIVATE && LOWORD(wparam) == WA_INACTIVE) {
      if (lparam) CheckBlur(reinterpret_cast<HWND>(lparam));
      else ::PostMessageW(window_, kCheckBlur, 0, 0);
      return 0;
    }
    // A hidden tray menu owner must not focus its Flutter child.
    if (message == WM_ACTIVATE && !::IsWindowVisible(window_)) return 0;
  }
  if (message == kTrayCallback) {
    switch (LOWORD(lparam)) {
      case NIN_SELECT:
      case NIN_KEYSELECT:
        if (mode_ == PanelMode::kPanel) TogglePanel();
        else ShowMain();
        break;
      case WM_CONTEXTMENU:
        ShowMenu(GET_X_LPARAM(wparam), GET_Y_LPARAM(wparam));
        break;
      default:
        break;
    }
    return 0;
  }
  if (taskbar_created_ != 0 && message == taskbar_created_) {
    // Explorer (re)started: its notification area forgot the icon, or it
    // was not ready when setTray first asked (sign-in). Add it now if Dart
    // wants it, installed before or never.
    if (tray_wanted_) {
      tray_installed_ = false;
      tray_retry_attempt_ = 0;
      RetryTray();
    }
    return std::nullopt;
  }
  if (message == WM_TIMER &&
      wparam == static_cast<WPARAM>(ares::desktop::kTrayRetryTimerId)) {
    ::KillTimer(window_, ares::desktop::kTrayRetryTimerId);
    tray_retry_pending_ = false;
    RetryTray();
    return 0;
  }
  if (message == kCapturePicked) {
    auto* picked = reinterpret_cast<ares::capture::Picked*>(lparam);
    if (!capture_result_) {
      ares::capture::Release(picked);
    } else if (!picked) {
      FinishCapture(std::string(), "cancelled");
    } else {
      ares::capture::CaptureAsync(window_, kCaptureDone, picked,
                                  capture_directory_);
    }
    return 0;
  }
  if (message == kCaptureDone) {
    std::unique_ptr<ares::capture::Outcome> outcome(
        reinterpret_cast<ares::capture::Outcome*>(lparam));
    if (outcome && capture_result_) {
      FinishCapture(outcome->path, outcome->error);
    }
    return 0;
  }
  if (const char* event = ares::desktop::PowerEventName(
          message, static_cast<unsigned long long>(wparam))) {
    if (power_) {
      power_->InvokeMethod("onPowerEvent",
                           std::make_unique<EncodableValue>(event));
    }
    return std::nullopt;  // Default handling still applies.
  }
  if (message == WM_HOTKEY &&
      wparam == static_cast<WPARAM>(ares::desktop::kHotkeyId)) {
    if (hotkey_registered_ && hotkey_) {
      // Quick entry starts as a child process; Dart passes its pid to
      // allowForeground so only that process may take the foreground.
      hotkey_->InvokeMethod("onHotKey", nullptr);
    }
    return 0;
  }
  if (message == WM_CLOSE) {
    const auto action = ares::desktop::PanelClose(
        mode_, quitting_, close_to_tray_ && tray_installed_);
    if (action == ares::desktop::CloseAction::kExit) return std::nullopt;
    DismissPanel();
    if (action == ares::desktop::CloseAction::kCollapse) {
      shell_->InvokeMethod("onPanelCollapse", nullptr);
    }
    return 0;
  }
  return std::nullopt;
}
