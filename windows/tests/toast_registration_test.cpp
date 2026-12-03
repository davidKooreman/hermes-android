#include "../runner/toast_registration_logic.h"
#include <cassert>

int main() {
  using namespace ares::toast;
  // Shell open commands as Inno and the runner write them, and unquoted forms.
  assert(CommandExecutable(L"\"C:\\Apps\\Ares\\ares.exe\" \"%1\"") ==
         L"C:\\Apps\\Ares\\ares.exe");
  assert(CommandExecutable(L"  \"C:\\Program Files\\Ares\\ares.exe\" \"%1\"") ==
         L"C:\\Program Files\\Ares\\ares.exe");
  assert(CommandExecutable(L"C:\\Apps\\ares.exe %1") == L"C:\\Apps\\ares.exe");
  assert(CommandExecutable(L"C:\\Apps\\ares.exe") == L"C:\\Apps\\ares.exe");
  assert(CommandExecutable(L"").empty());
  assert(CommandExecutable(L"   ").empty());
  assert(CommandExecutable(L"\"C:\\unterminated").empty());
  // The runner's own registration round-trips.
  const std::wstring exe = L"C:\\Users\\Sam Russell\\Downloads\\Ares\\ares.exe";
  assert(HandlerCommand(exe) == L"\"" + exe + L"\" \"%1\"");
  assert(CommandExecutable(HandlerCommand(exe)) == exe);
  // Missing or broken handlers are (re)registered; a live one is kept.
  assert(ShouldRegisterHandler(L"", false));
  assert(ShouldRegisterHandler(L"C:\\Old\\ares.exe", false));
  assert(!ShouldRegisterHandler(L"C:\\Installed\\ares.exe", true));
  return 0;
}
