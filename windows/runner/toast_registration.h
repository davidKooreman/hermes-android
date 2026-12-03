#pragma once
#include <string>

namespace ares::toast {
// The executable Windows starts for an `ares-notification:` click (the
// per-user registration first, then any machine-wide one), or empty.
std::wstring RegisteredHandlerExe();
bool FileExists(const std::wstring& path);

// Unpackaged primary window only, before any toast is posted. Registers this
// copy's per-user toast identity: the AppUserModelId key Windows uses to show
// a desktop sender without a Start menu shortcut, and the click handler when
// none is registered or the registered executable is gone. Best effort and
// never throws; a failed write leaves posting to report its own error.
void EnsureDirectIdentity();
}  // namespace ares::toast
