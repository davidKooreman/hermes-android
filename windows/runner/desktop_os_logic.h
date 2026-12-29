#pragma once

// Platform-free rules for the Windows desktop integration (tray, hotkey,
// power events). No windows.h here: the values are the documented Win32
// constants, so this header compiles and is unit-tested with
// clang++ -std=c++17 -Wall -Wextra -Werror on any host
// (tool/native_tests/run.sh).

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace ares::desktop {

enum class PanelMode { kOff, kPanel, kWindow };

inline std::optional<PanelMode> ParsePanelMode(std::string_view mode) {
  if (mode == "off") return PanelMode::kOff;
  if (mode == "panel") return PanelMode::kPanel;
  if (mode == "window") return PanelMode::kWindow;
  return std::nullopt;
}

enum class CloseAction { kExit, kHide, kCollapse };

inline CloseAction PanelClose(PanelMode mode, bool quitting, bool tray_hide) {
  if (quitting) return CloseAction::kExit;
  if (mode == PanelMode::kWindow) return CloseAction::kCollapse;
  return mode == PanelMode::kPanel || tray_hide ? CloseAction::kHide
                                               : CloseAction::kExit;
}

inline bool SuppressToggle(std::optional<uint64_t> blur_ms, uint64_t now_ms) {
  return blur_ms && now_ms - *blur_ms < 300;
}

inline bool HideOnBlur(PanelMode mode, bool visible, bool pinned, bool ours) {
  return mode == PanelMode::kPanel && visible && !pinned && !ours;
}

// Whether a window is an app someone was working in, so that it gets the
// keyboard back when the panel goes away. The taskbar, the tray overflow and
// overlays are tool windows or refuse activation.
inline bool TakesFocusBack(bool visible, bool minimized, bool cloaked,
                           bool tool_window, bool no_activate) {
  return visible && !minimized && !cloaked && !tool_window && !no_activate;
}

struct PanelRect {
  int x, y, width, height;
};

inline int PanelExtent(double logical, double scale, int available) {
  if (!(logical > 0)) return 1;
  const double pixels = std::min(logical * scale, static_cast<double>(available));
  return std::max(1, static_cast<int>(std::round(pixels)));
}

inline PanelRect PlacePanel(PanelRect work, std::optional<PanelRect> icon,
                            double width, double height, double scale = 1) {
  const int gap = static_cast<int>(std::round(8 * scale));
  const int dx = std::min(gap, std::max(0, (work.width - 1) / 2));
  const int dy = std::min(gap, std::max(0, (work.height - 1) / 2));
  const int w = PanelExtent(width, scale, work.width - 2 * dx);
  const int h = PanelExtent(height, scale, work.height - 2 * dy);
  const int left = work.x + dx, top = work.y + dy;
  const int right = work.x + work.width - dx - w;
  const int bottom = work.y + work.height - dy - h;
  if (!icon) return {right, bottom, w, h};

  // An overflow flyout can be inside the work area. Use its nearest edge,
  // preferring a horizontal bar at a corner.
  const int cx = icon->x + icon->width / 2;
  const int cy = icon->y + icon->height / 2;
  const int l = cx - work.x, r = work.width - l;
  const int t = cy - work.y, b = work.height - t;
  if (std::min(l, r) < std::min(t, b)) {
    return {l < r ? left : right, std::clamp(cy - h / 2, top, bottom), w, h};
  }
  return {std::clamp(cx - w / 2, left, right), t < b ? top : bottom, w, h};
}

// ---- Text -----------------------------------------------------------------

// UTF-8 to UTF-16 for menu labels and the tooltip. Invalid sequences become
// U+FFFD; C0/C1 controls and DEL are dropped so a label cannot carry
// terminal or bidi-free control bytes into a shell menu. At most [max_units]
// code units are kept, never splitting a surrogate pair.
inline std::u16string MenuTextFromUtf8(std::string_view text,
                                       size_t max_units) {
  std::u16string out;
  size_t i = 0;
  auto append = [&](char32_t cp) {
    if (cp < 0x20 || (cp >= 0x7F && cp < 0xA0)) return;
    const size_t need = cp >= 0x10000 ? 2 : 1;
    if (out.size() + need > max_units) {
      i = text.size();  // Stop: never emit half a pair.
      return;
    }
    if (cp >= 0x10000) {
      cp -= 0x10000;
      out.push_back(static_cast<char16_t>(0xD800 + (cp >> 10)));
      out.push_back(static_cast<char16_t>(0xDC00 + (cp & 0x3FF)));
    } else {
      out.push_back(static_cast<char16_t>(cp));
    }
  };
  while (i < text.size()) {
    const auto b0 = static_cast<unsigned char>(text[i]);
    size_t len = 0;
    char32_t cp = 0;
    if (b0 < 0x80) {
      len = 1;
      cp = b0;
    } else if ((b0 & 0xE0) == 0xC0) {
      len = 2;
      cp = b0 & 0x1F;
    } else if ((b0 & 0xF0) == 0xE0) {
      len = 3;
      cp = b0 & 0x0F;
    } else if ((b0 & 0xF8) == 0xF0) {
      len = 4;
      cp = b0 & 0x07;
    }
    bool valid = len != 0 && i + len <= text.size();
    for (size_t k = 1; valid && k < len; ++k) {
      const auto b = static_cast<unsigned char>(text[i + k]);
      if ((b & 0xC0) != 0x80) {
        valid = false;
      } else {
        cp = (cp << 6) | (b & 0x3F);
      }
    }
    // Reject overlong forms, surrogates and values past U+10FFFF.
    if (valid && ((len == 2 && cp < 0x80) || (len == 3 && cp < 0x800) ||
                  (len == 4 && cp < 0x10000) || cp > 0x10FFFF ||
                  (cp >= 0xD800 && cp <= 0xDFFF))) {
      valid = false;
    }
    if (!valid) {
      append(0xFFFD);
      i += 1;
      continue;
    }
    i += len;
    append(cp);
  }
  return out;
}

// ---- Tray menu ------------------------------------------------------------

// Shell_NotifyIcon's szTip holds 128 wide characters including the NUL.
inline constexpr size_t kTrayTipUnits = 127;
inline constexpr size_t kTrayLabelUnits = 64;
inline constexpr size_t kTrayMaxItems = 16;
// Menu command ids: an item's id is kTrayFirstCommand + its index.
inline constexpr unsigned kTrayFirstCommand = 0xA100;

struct TrayItem {
  std::string id;
  std::u16string label;
  bool checked = false;
  bool separator_before = false;
};

// Item ids are Dart-defined action names: lower-case words and hyphens.
inline bool ValidTrayItemId(std::string_view id) {
  if (id.empty() || id.size() > 32) return false;
  for (char c : id) {
    if (!((c >= 'a' && c <= 'z') || c == '-')) return false;
  }
  return true;
}

// The item index for a TrackPopupMenu result, or nothing for 0 (dismissed)
// and any command this menu did not create.
inline std::optional<size_t> TrayIndexForCommand(unsigned command,
                                                 size_t count) {
  if (command < kTrayFirstCommand) return std::nullopt;
  const size_t index = command - kTrayFirstCommand;
  if (index >= count) return std::nullopt;
  return index;
}

// Explorer may not be ready when Ares starts at sign-in, so a failed
// NIM_ADD is retried: on TaskbarCreated, and on a short backoff timer.
// Returns the wait before retry |attempt| (0-based) in milliseconds, or 0
// when the timer gives up (TaskbarCreated still re-adds the icon later).
inline constexpr unsigned kTrayRetryTimerId = 0xA7E6;
inline unsigned TrayRetryDelayMs(unsigned attempt) {
  constexpr unsigned kDelays[] = {1000, 2000, 4000, 8000, 15000, 30000};
  return attempt < sizeof(kDelays) / sizeof(kDelays[0]) ? kDelays[attempt]
                                                         : 0;
}

// The child process quick entry was started as, which alone may take the
// foreground (AllowSetForegroundWindow(pid), never ASFW_ANY). Process ids
// are positive DWORDs; 0 and ASFW_ANY ((DWORD)-1) are refused.
inline bool ValidForegroundPid(long long pid) {
  return pid > 0 && pid < 0xFFFFFFFFLL;
}

// ---- Global hotkey ---------------------------------------------------------

// RegisterHotKey modifiers (winuser.h) and the app's hotkey id (0-0xBFFF).
inline constexpr unsigned kModAlt = 0x0001;
inline constexpr unsigned kModControl = 0x0002;
inline constexpr unsigned kModShift = 0x0004;
inline constexpr unsigned kModNoRepeat = 0x4000;
inline constexpr int kHotkeyId = 0xA7E5;

// The virtual-key code for a shortcuts_store key name, or nothing.
inline std::optional<unsigned> VirtualKeyForName(std::string_view name) {
  if (name.size() == 4 && name.substr(0, 3) == "key" && name[3] >= 'A' &&
      name[3] <= 'Z') {
    return static_cast<unsigned>(name[3]);  // VK_A..VK_Z == 'A'..'Z'
  }
  if (name.size() == 6 && name.substr(0, 5) == "digit" && name[5] >= '0' &&
      name[5] <= '9') {
    return static_cast<unsigned>(name[5]);  // VK_0..VK_9 == '0'..'9'
  }
  struct Entry {
    std::string_view name;
    unsigned vk;
  };
  static constexpr Entry kTable[] = {
      {"space", 0x20},        {"enter", 0x0D},       {"escape", 0x1B},
      {"tab", 0x09},          {"comma", 0xBC},       {"period", 0xBE},
      {"slash", 0xBF},        {"semicolon", 0xBA},   {"quoteSingle", 0xDE},
      {"backslash", 0xDC},    {"minus", 0xBD},       {"equal", 0xBB},
      {"bracketLeft", 0xDB},  {"bracketRight", 0xDD}, {"backquote", 0xC0},
      {"arrowLeft", 0x25},    {"arrowUp", 0x26},     {"arrowRight", 0x27},
      {"arrowDown", 0x28},    {"home", 0x24},        {"end", 0x23},
      {"pageUp", 0x21},       {"pageDown", 0x22},    {"insert", 0x2D},
      {"delete", 0x2E},
  };
  for (const auto& entry : kTable) {
    if (entry.name == name) return entry.vk;
  }
  return std::nullopt;
}

struct HotkeyRequest {
  unsigned vk;
  unsigned modifiers;
};

// RegisterHotKey arguments for a chord, or nothing when it is not allowed:
// the Windows key belongs to the shell, and Ctrl or Alt is required so
// ordinary typing never triggers it.
inline std::optional<HotkeyRequest> HotkeyFor(std::string_view key, bool meta,
                                              bool ctrl, bool alt,
                                              bool shift) {
  if (meta || !(ctrl || alt)) return std::nullopt;
  const auto vk = VirtualKeyForName(key);
  if (!vk) return std::nullopt;
  unsigned modifiers = kModNoRepeat;
  if (ctrl) modifiers |= kModControl;
  if (alt) modifiers |= kModAlt;
  if (shift) modifiers |= kModShift;
  return HotkeyRequest{*vk, modifiers};
}

// ---- Power ---------------------------------------------------------------

inline constexpr unsigned kWmPowerBroadcast = 0x0218;
inline constexpr unsigned kWmWtsSessionChange = 0x02B1;
inline constexpr unsigned long long kPbtApmSuspend = 0x0004;
inline constexpr unsigned long long kPbtApmResumeSuspend = 0x0007;
inline constexpr unsigned long long kPbtApmResumeAutomatic = 0x0012;
inline constexpr unsigned long long kWtsSessionLock = 0x7;
inline constexpr unsigned long long kWtsSessionUnlock = 0x8;

// The onPowerEvent name for a window message, or nullptr when the message
// is not a suspend/resume or lock/unlock notification.
inline const char* PowerEventName(unsigned message, unsigned long long wparam) {
  if (message == kWmPowerBroadcast) {
    if (wparam == kPbtApmSuspend) return "suspend";
    if (wparam == kPbtApmResumeSuspend || wparam == kPbtApmResumeAutomatic) {
      return "resume";
    }
  }
  if (message == kWmWtsSessionChange) {
    if (wparam == kWtsSessionLock) return "lock";
    if (wparam == kWtsSessionUnlock) return "unlock";
  }
  return nullptr;
}

// Keep-awake requests by owner. The OS flag is on while any owner wants it.
class AwakeOwners {
 public:
  // Records [owner]'s wish; returns true when the combined state changed.
  bool Set(const std::string& owner, bool enabled) {
    const bool before = Any();
    if (enabled) {
      bool known = false;
      for (const auto& o : owners_) known = known || o == owner;
      if (!known && owners_.size() < 32) owners_.push_back(owner);
    } else {
      std::vector<std::string> kept;
      for (const auto& o : owners_) {
        if (o != owner) kept.push_back(o);
      }
      owners_.swap(kept);
    }
    return Any() != before;
  }

  bool Any() const { return !owners_.empty(); }

  void Clear() { owners_.clear(); }

 private:
  std::vector<std::string> owners_;
};

}  // namespace ares::desktop
