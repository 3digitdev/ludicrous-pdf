#include "viewer.h"
#include <shellapi.h>

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR, int show) {
  int argc = 0;
  auto args = CommandLineToArgvW(GetCommandLineW(), &argc);
  Viewer viewer;
  int result = viewer.run(instance, show, args && argc > 1 ? args[1] : nullptr);
  LocalFree(args);
  return result;
}
