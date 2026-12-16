#include "viewer.h"
#include <dwmapi.h>

namespace {
INT_PTR CALLBACK progressProc(HWND h, UINT msg, WPARAM w, LPARAM l) {
  if (msg == WM_INITDIALOG) {
    SetWindowLongPtrW(h, DWLP_USER, l);
    return TRUE;
  }
  auto desk = reinterpret_cast<Desk *>(GetWindowLongPtrW(h, DWLP_USER));
  if (!desk)
    return FALSE;
  if (msg == WM_CLOSE || (msg == WM_COMMAND && LOWORD(w) == IDCANCEL)) {
    desk->update.cancel = true;
    DestroyWindow(h);
    return TRUE;
  }
  if (msg == WM_DESTROY)
    desk->update.progress = nullptr;
  return FALSE;
}
bool installed() {
  wchar_t folder[32768]{}, exe[32768]{};
  DWORD n = sizeof(folder);
  if (RegGetValueW(
          HKEY_CURRENT_USER,
          L"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\3digitdev.LudicrousPDF_is1",
          L"Inno Setup: App Path", RRF_RT_REG_SZ | RRF_SUBKEY_WOW6464KEY, nullptr, folder,
          &n) != ERROR_SUCCESS ||
      !GetModuleFileNameW(nullptr, exe, 32768))
    return false;
  return !_wcsicmp((fs::path(folder) / L"LudicrousPDF.exe").c_str(), exe);
}
bool confirm(HWND owner, const updates::Offer &offer, bool reopen) {
  auto title = L"Ludicrous PDF " + offer.version + L" is available";
  wstring body = L"Current version: " + updates::version() + L"    \u00b7    " +
                 std::to_wstring((offer.size + 1048575) / 1048576) + L" MB\n\n";
  if (!installed())
    body += L"Setup will install or update the copy for your Windows account. "
            L"This portable copy will stay where it is.\n\n";
  body += L"After the download is verified, you can save any edits before the app restarts.";
  if (reopen)
    body += L" Your PDFs will reopen.";
  TASKDIALOG_BUTTON buttons[] = {{1001, L"Install Update"}, {IDCANCEL, L"Remind Me Later"}};
  TASKDIALOGCONFIG config{sizeof(config)};
  config.hwndParent = owner;
  config.dwFlags =
      TDF_ALLOW_DIALOG_CANCELLATION | TDF_POSITION_RELATIVE_TO_WINDOW | TDF_SIZE_TO_CONTENT;
  config.pszWindowTitle = product;
  config.pszMainInstruction = title.c_str();
  config.pszContent = body.c_str();
  if (!offer.notes.empty()) {
    config.pszExpandedInformation = offer.notes.c_str();
    config.pszCollapsedControlText = L"Show release notes";
    config.pszExpandedControlText = L"Hide release notes";
  }
  config.pButtons = buttons;
  config.cButtons = 2;
  config.nDefaultButton = IDCANCEL;
  int answer = 0;
  return SUCCEEDED(TaskDialogIndirect(&config, &answer, nullptr, nullptr)) && answer == 1001;
}
} // namespace

void Desk::updateTimer() {
  KillTimer(main, 23);
  if (prefs.updates && !tests)
    SetTimer(main, 23, 3600000, nullptr);
}
void Desk::checkUpdates(bool manual) {
  if (tests || exiting || update.installing || update.prompting)
    return;
  if (update.worker.joinable()) {
    if (manual) {
      if (update.progress)
        SetForegroundWindow(update.progress);
      else
        MessageBoxW(main, L"An update check is already running.", product, MB_OK);
    }
    return;
  }
  update.manual = manual;
  update.offer.reset();
  startUpdateWorker(false);
}
void Desk::startUpdateWorker(bool downloading) {
  update.cancel = false;
  if (downloading || update.manual) {
    auto h = CreateDialogParamW(instance, MAKEINTRESOURCEW(14), main, progressProc, LPARAM(this));
    if (!h) {
      MessageBoxW(main, L"Could not open the update window.", product, MB_OK | MB_ICONERROR);
      return;
    }
    update.progress = h;
    BOOL darkTitle = dark;
    DwmSetWindowAttribute(h, DWMWA_USE_IMMERSIVE_DARK_MODE, &darkTitle, sizeof(darkTitle));
    if (downloading) {
      auto label = L"Downloading Ludicrous PDF " + update.offer->version + L"\u2026";
      SetDlgItemTextW(h, 81, label.c_str());
    } else {
      auto bar = GetDlgItem(h, 82);
      SetWindowLongPtrW(bar, GWL_STYLE, GetWindowLongPtrW(bar, GWL_STYLE) | PBS_MARQUEE);
      SendMessageW(bar, PBM_SETMARQUEE, TRUE, 40);
    }
    ShowWindow(h, SW_SHOW);
  }
  update.worker = std::thread([this, downloading, h = main, base = home] {
    auto hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    bool success = false;
    try {
      updates::Fetch fetch = [&](const wstring &url, const updates::Sink &sink) {
        updates::get(url, sink, update.cancel);
      };
      if (downloading) {
        update.installer = updates::download(fetch, *update.offer, base, [&](int percent) {
          PostMessageW(h, updateProgress, percent, 0);
        });
      } else {
        update.offer = updates::discover(fetch, updates::releaseKey(), updates::version());
      }
      success = true;
    } catch (...) {
    }
    if (SUCCEEDED(hr))
      CoUninitialize();
    update.downloading = downloading;
    update.success = success;
    update.completed = true;
    PostMessageW(h, updateResult, 0, 0);
  });
}
void Desk::updateFinished() {
  if (!update.completed.exchange(false) || !update.worker.joinable())
    return;
  update.worker.join();
  const bool downloading = update.downloading, success = update.success;
  if (update.progress)
    DestroyWindow(update.progress);
  if (update.cancel || exiting || (!downloading && !update.manual && !prefs.updates)) {
    update.installer.reset();
    return;
  }
  if (!success) {
    if (downloading || update.manual)
      MessageBoxW(main,
                  downloading
                      ? L"Could not download or verify the installer. No changes were made. Please "
                        L"try again."
                      : L"Could not check for a signed Windows update. Please try again later.",
                  product, MB_OK | MB_ICONWARNING);
    return;
  }
  if (downloading) {
    if (!update.installer || !IsWindowEnabled(main) || exporting ||
        std::any_of(docs.begin(), docs.end(), [](auto v) {
          return v->closing || v->checkingClose || v->loading || v->saving ||
                 !IsWindowEnabled(v->frame());
        })) {
      update.installer.reset();
      MessageBoxW(main,
                  L"Finish opening, saving or closing documents, then check for updates again.",
                  product, MB_OK);
      return;
    }
    update.installing = true;
    closeAll();
    return;
  }
  if (!update.offer) {
    if (update.manual)
      MessageBoxW(main, L"Ludicrous PDF is up to date.", product, MB_OK);
    return;
  }
  if (!update.manual &&
      (IsIconic(main) || !IsWindowEnabled(main) ||
       (update.deferred == update.offer->version && GetTickCount64() < update.remindAt)))
    return;
  update.prompting = true;
  bool install = confirm(main, *update.offer, prefs.reopen);
  update.prompting = false;
  if (exiting)
    return;
  if (install)
    startUpdateWorker(true);
  else {
    update.deferred = update.offer->version;
    update.remindAt = GetTickCount64() + 24ULL * 60 * 60 * 1000;
  }
}
