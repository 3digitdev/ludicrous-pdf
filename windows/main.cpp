#include "viewer.h"
#include <shellapi.h>

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR, int show) {
  int argc = 0;
  auto args = CommandLineToArgvW(GetCommandLineW(), &argc);
  HANDLE running = CreateMutexW(nullptr, FALSE, L"Local\\3digitdev.LudicrousPDF.Viewer");
  Viewer viewer;
  int result = viewer.run(instance, show, args && argc > 1 ? args[1] : nullptr);
  if (running)
    CloseHandle(running);
  LocalFree(args);
  return result;
}
