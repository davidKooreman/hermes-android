#include "toast_registration.h"

#include <windows.h>
#include <shlobj.h>
#include <shlwapi.h>

#include <vector>

#include "toast_activation.h"
#include "toast_registration_logic.h"

namespace ares::toast {
namespace {
constexpr wchar_t kProtocolKey[] = L"Software\\Classes\\ares-notification";
constexpr wchar_t kCommandKey[] =
    L"Software\\Classes\\ares-notification\\shell\\open\\command";
constexpr wchar_t kIconFile[] = L"ares_notification.png";

std::wstring ModulePath() {
  std::vector<wchar_t> buffer(MAX_PATH);
  for (;;) {
    const DWORD length = ::GetModuleFileNameW(
        nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
    if (length == 0) return {};
    if (length < buffer.size()) return std::wstring(buffer.data(), length);
    if (buffer.size() >= 32768) return {};
    buffer.resize(buffer.size() * 2);
  }
}

std::wstring ReadUserString(const wchar_t* subkey, const wchar_t* name) {
  DWORD bytes = 0;
  if (::RegGetValueW(HKEY_CURRENT_USER, subkey, name, RRF_RT_REG_SZ, nullptr,
                     nullptr, &bytes) != ERROR_SUCCESS ||
      bytes < sizeof(wchar_t)) {
    return {};
  }
  std::wstring value(bytes / sizeof(wchar_t), L'\0');
  if (::RegGetValueW(HKEY_CURRENT_USER, subkey, name, RRF_RT_REG_SZ, nullptr,
                     value.data(), &bytes) != ERROR_SUCCESS) {
    return {};
  }
  const auto end = value.find(L'\0');
  if (end != std::wstring::npos) value.resize(end);
  return value;
}

bool WriteUserString(const wchar_t* subkey, const wchar_t* name,
                     const std::wstring& value) {
  return ::RegSetKeyValueW(
             HKEY_CURRENT_USER, subkey, name, REG_SZ, value.c_str(),
             static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t))) ==
         ERROR_SUCCESS;
}

void RegisterHandler(const std::wstring& exe) {
  const bool written =
      WriteUserString(kProtocolKey, nullptr, L"URL:Ares notification") &&
      WriteUserString(kProtocolKey, L"URL Protocol", L"") &&
      WriteUserString(kCommandKey, nullptr, HandlerCommand(exe));
  if (written) ::SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, nullptr, nullptr);
}

void RegisterAppUserModelId(const std::wstring& exe) {
  const std::wstring key =
      std::wstring(L"Software\\Classes\\AppUserModelId\\") + kDirectId;
  if (ReadUserString(key.c_str(), L"DisplayName").empty()) {
    WriteUserString(key.c_str(), L"DisplayName", L"Ares");
  }
  // Another installed copy's icon is kept while it exists.
  if (!FileExists(ReadUserString(key.c_str(), L"IconUri"))) {
    const auto slash = exe.find_last_of(L"\\/");
    if (slash == std::wstring::npos) return;
    const std::wstring icon = exe.substr(0, slash + 1) + kIconFile;
    if (FileExists(icon)) WriteUserString(key.c_str(), L"IconUri", icon);
  }
}
}  // namespace

bool FileExists(const std::wstring& path) {
  if (path.empty()) return false;
  const DWORD attributes = ::GetFileAttributesW(path.c_str());
  return attributes != INVALID_FILE_ATTRIBUTES &&
         !(attributes & FILE_ATTRIBUTE_DIRECTORY);
}

std::wstring RegisteredHandlerExe() {
  wchar_t command[4096];
  DWORD count = ARRAYSIZE(command);
  if (FAILED(::AssocQueryStringW(ASSOCF_IS_PROTOCOL | ASSOCF_NOTRUNCATE,
                                 ASSOCSTR_COMMAND, L"ares-notification",
                                 L"open", command, &count))) {
    return {};
  }
  return CommandExecutable(command);
}

void EnsureDirectIdentity() {
  const std::wstring exe = ModulePath();
  if (exe.empty()) return;
  RegisterAppUserModelId(exe);
  const std::wstring registered = RegisteredHandlerExe();
  if (ShouldRegisterHandler(registered, FileExists(registered))) {
    RegisterHandler(exe);
  }
}
}  // namespace ares::toast
