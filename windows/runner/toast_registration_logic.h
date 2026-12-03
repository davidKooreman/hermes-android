#pragma once

#include <cwctype>
#include <string>
#include <string_view>

// Pure decisions behind the unpackaged (direct) toast identity, kept free of
// Win32 calls so windows/tests can check them on any MSVC.
namespace ares::toast {

// The executable named by a shell `open` command such as
// `"C:\Apps\Ares\ares.exe" "%1"` or `C:\Apps\ares.exe %1`.
inline std::wstring CommandExecutable(std::wstring_view command) {
  size_t start = 0;
  while (start < command.size() && std::iswspace(command[start])) ++start;
  command.remove_prefix(start);
  if (command.empty()) return {};
  if (command.front() == L'"') {
    const auto end = command.find(L'"', 1);
    if (end == std::wstring_view::npos) return {};
    return std::wstring(command.substr(1, end - 1));
  }
  const auto end = command.find_first_of(L" \t");
  return std::wstring(command.substr(0, end));
}

// The handler command this copy registers for its own toast clicks.
inline std::wstring HandlerCommand(std::wstring_view exe) {
  return L"\"" + std::wstring(exe) + L"\" \"%1\"";
}

// Whether this copy should (re)register the per-user `ares-notification:`
// handler. Missing or broken handlers are repaired, so a copy that was never
// installed, was moved, or outlived its uninstaller still gets clickable
// toasts. A handler that names another copy which still exists is left alone:
// warm clicks reach the running window through the shared single-instance
// class whichever copy Windows starts, and cold clicks open that installed
// copy, which reads the same per-user ticket ledger.
inline bool ShouldRegisterHandler(std::wstring_view registered_exe,
                                  bool registered_exe_exists) {
  return registered_exe.empty() || !registered_exe_exists;
}

}  // namespace ares::toast
