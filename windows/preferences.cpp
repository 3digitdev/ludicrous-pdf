#include "viewer.h"
#include <commdlg.h>
#include <dwmapi.h>
#include <shlobj.h>
#include <uxtheme.h>
#include <fstream>
#include <iomanip>
#include <set>
#include <cmath>

wstring labelText(HWND h) {
  wstring s(GetWindowTextLengthW(h) + 1, 0);
  s.resize(GetWindowTextW(h, s.data(), int(s.size())));
  return s;
}
wstring localName(const wstring &path) {
  return fs::path(path).filename().wstring();
}
wstring menuText(wstring s) {
  for (size_t i = 0; (i = s.find(L'&', i)) != wstring::npos; i += 2)
    s.insert(i, L"&");
  std::replace(s.begin(), s.end(), L'\t', L' ');
  return s;
}
wstring dialogFile(HWND owner, bool save, const wchar_t *ext, wstring name) {
  name.resize(32768, 0);
  OPENFILENAMEW of{sizeof(of)};
  of.hwndOwner = owner;
  of.lpstrFile = name.data();
  of.nMaxFile = DWORD(name.size());
  of.lpstrDefExt = ext;
  of.lpstrFilter = !wcscmp(ext, L"tandem")
                       ? L"Tandem workspaces and package manifests\0*.tandem\0\0"
                   : !wcscmp(ext, L"tandempdf") ? L"Portable Tandem folder\0*.tandempdf\0\0"
                   : save ? L"PDF documents\0*.pdf\0\0"
                          : L"PDF and Tandem documents\0*.pdf;*.tandem\0All files\0*.*\0\0";
  of.Flags = OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR | OFN_DONTADDTORECENT |
             (save ? OFN_OVERWRITEPROMPT : OFN_FILEMUSTEXIST);
  if (save ? GetSaveFileNameW(&of) : GetOpenFileNameW(&of))
    return name.c_str();
  return {};
}

namespace {
struct Ask {
  wstring title, value;
  int max;
};
INT_PTR CALLBACK askProc(HWND h, UINT m, WPARAM w, LPARAM l) {
  auto a = reinterpret_cast<Ask *>(GetWindowLongPtrW(h, DWLP_USER));
  if (m == WM_INITDIALOG) {
    a = reinterpret_cast<Ask *>(l);
    SetWindowLongPtrW(h, DWLP_USER, l);
    SetWindowTextW(h, a->title.c_str());
    SendDlgItemMessageW(h, 50, EM_SETLIMITTEXT, a->max, 0);
    SetDlgItemTextW(h, 50, a->value.c_str());
    SendDlgItemMessageW(h, 50, EM_SETSEL, 0, -1);
    return TRUE;
  }
  if (m == WM_COMMAND && (LOWORD(w) == IDOK || LOWORD(w) == IDCANCEL)) {
    if (LOWORD(w) == IDOK)
      a->value = labelText(GetDlgItem(h, 50));
    EndDialog(h, LOWORD(w));
    return TRUE;
  }
  return FALSE;
}
int CALLBACK family(const LOGFONTW *lf, const TEXTMETRICW *, DWORD, LPARAM p) {
  if (lf->lfFaceName[0] != L'@')
    reinterpret_cast<std::set<wstring> *>(p)->insert(lf->lfFaceName);
  return 1;
}
void sync(HWND h, Desk &app) {
  auto &p = app.prefs;
  auto select = [&](int id, int idx) { SendDlgItemMessageW(h, id, CB_SETCURSEL, idx, 0); };
  select(51, p.appearance);
  select(63, p.rainbowIcon ? 1 : 0);
  int i = int(SendDlgItemMessageW(h, 52, CB_FINDSTRINGEXACT, -1, LPARAM(p.family.c_str())));
  select(52, std::max(0, i));
  select(53, p.size - 11);
  select(55, p.fit == FitMode::Width ? 0 : p.fit == FitMode::Page ? 1 : 2);
  for (int id : {56, 57, 58, 62})
    SetWindowTheme(GetDlgItem(h, id), app.dark ? L"DarkMode_Explorer" : L"Explorer", nullptr);
  CheckDlgButton(h, 56, p.sidebar);
  CheckDlgButton(h, 57, p.links);
  CheckDlgButton(h, 58, p.updates);
  CheckDlgButton(h, 62, p.reopen);
  SendDlgItemMessageW(h, 54, WM_SETFONT, WPARAM(app.font), TRUE);
  BOOL dark = app.dark;
  DwmSetWindowAttribute(h, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark, sizeof(dark));
  InvalidateRect(h, nullptr, TRUE);
}
INT_PTR CALLBACK prefsProc(HWND h, UINT m, WPARAM w, LPARAM l) {
  auto app = reinterpret_cast<Desk *>(GetWindowLongPtrW(h, DWLP_USER));
  if (m == WM_INITDIALOG) {
    SetWindowLongPtrW(h, DWLP_USER, l);
    app = reinterpret_cast<Desk *>(l);
    auto add = [&](int id, wstring t) {
      SendDlgItemMessageW(h, id, CB_ADDSTRING, 0, LPARAM(t.c_str()));
    };
    for (auto n : {L"System", L"Light", L"Dark"})
      add(51, n);
    add(63, L"Print Shop");
    add(63, L"Rainbow");
    std::set<wstring> fonts;
    LOGFONTW lf{};
    lf.lfCharSet = DEFAULT_CHARSET;
    HDC dc = GetDC(h);
    EnumFontFamiliesExW(dc, &lf, family, LPARAM(&fonts), 0);
    ReleaseDC(h, dc);
    add(52, L"System");
    for (auto &n : fonts)
      add(52, n);
    for (int i = 11; i <= 20; ++i)
      add(53, std::to_wstring(i) + L" pt");
    for (auto n : {L"Fit Width", L"Fit Page", L"Actual Size"})
      add(55, n);
    sync(h, *app);
    return TRUE;
  }
  if (!app)
    return FALSE;
  if (m == WM_CTLCOLORSTATIC || m == WM_CTLCOLORDLG) {
    SetTextColor(HDC(w), app->fg);
    SetBkColor(HDC(w), app->bg);
    return INT_PTR(app->background);
  }
  if (m == WM_COMMAND) {
    int id = LOWORD(w);
    if (id == IDOK || id == IDCANCEL) {
      EndDialog(h, id);
      return TRUE;
    }
    if (HIWORD(w) != CBN_SELCHANGE &&
        !(((id >= 56 && id <= 59) || id == 62) && HIWORD(w) == BN_CLICKED))
      return FALSE;
    auto &p = app->prefs;
    auto index = [&](int n) { return int(SendDlgItemMessageW(h, n, CB_GETCURSEL, 0, 0)); };
    if (id == 59)
      p = {};
    else {
      p.appearance = index(51);
      p.rainbowIcon = index(63) == 1;
      p.family = labelText(GetDlgItem(h, 52));
      p.size = index(53) + 11;
      p.fit = index(55) == 0 ? FitMode::Width : index(55) == 1 ? FitMode::Page : FitMode::Manual;
      p.sidebar = IsDlgButtonChecked(h, 56);
      p.links = IsDlgButtonChecked(h, 57);
      p.updates = IsDlgButtonChecked(h, 58);
      p.reopen = IsDlgButtonChecked(h, 62);
    }
    app->appearance();
    app->store();
    app->updateTimer();
    sync(h, *app);
    return TRUE;
  }
  return FALSE;
}
} // namespace
std::optional<wstring> prompt(HWND h, wstring title, wstring value, int limit) {
  Ask ask{title, value, limit};
  if (DialogBoxParamW(nullptr, MAKEINTRESOURCEW(10), h, askProc, LPARAM(&ask)) != IDOK)
    return {};
  return ask.value;
}
void Desk::settings() {
  DialogBoxParamW(instance, MAKEINTRESOURCEW(11), GetActiveWindow(), prefsProc, LPARAM(this));
}
void Desk::read() {
  if (tests) {
    prefs.fit = FitMode::Page;
    prefs.sidebar = false;
    prefs.updates = false;
    prefs.appearance = 1;
    return;
  }
  if (home.empty()) {
    PWSTR p = nullptr;
    if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &p)))
      return;
    home = fs::path(p) / L"Ludicrous PDF";
    CoTaskMemFree(p);
  }
  std::error_code ec;
  fs::create_directories(home, ec);
  if (ec || fs::file_size(home / L"preferences.txt", ec) > 4000000)
    return;
  std::ifstream in(home / L"preferences.txt");
  std::string family;
  int fit;
  if (!(in >> prefs.appearance >> prefs.size >> fit >> prefs.sidebar >> prefs.links >>
        prefs.updates >> std::quoted(family))) {
    prefs = {};
    return;
  }
  prefs.family = wide(family);
  prefs.size = std::clamp(prefs.size, 11, 20);
  prefs.appearance = std::clamp(prefs.appearance, 0, 2);
  prefs.fit = FitMode(std::clamp(fit, 0, 2));
  char code;
  std::string path, title;
  int page;
  while (in >> code >> std::quoted(path)) {
    if (code == 'I')
      prefs.rainbowIcon = path == "rainbow";
    if (code == 'S') {
      std::string id;
      if (in >> previousSession.collapsed >> std::quoted(id)) {
        prefs.reopen = path != "off";
        previousSession.workspaceId = wide(id);
      }
    }
    if (code == 'D') {
      SavedTab tab;
      auto &v = tab.view;
      int mode;
      bool hasOffset;
      double x, y;
      if (!(in >> tab.selected >> tab.sidebar >> tab.side >> v.page >> mode >> v.zoom >>
            v.rotation >> v.continuous >> v.facing >> hasOffset >> x >> y))
        break;
      if (previousSession.tabs.size() >= 32 || path.empty() || path.size() > 32768 ||
          path.find('\0') != std::string::npos || v.page < 0 || mode < 0 || mode > 2 ||
          !(v.zoom >= .1 && v.zoom <= 5) || v.rotation < 0 || v.rotation > 3 || tab.side < -1 ||
          tab.side > 1 || !(std::abs(x) <= 100 && std::abs(y) <= 100))
        continue;
      tab.path = wide(path);
      v.fit = FitMode(mode);
      if (hasOffset)
        tab.offset = {{x, y}};
      previousSession.tabs.push_back(std::move(tab));
    }
    if (code == 'R' && recent.size() < 10)
      recent.push_back(wide(path));
    if (code == 'T' && savedPairs.size() < 1000)
      savedPairs.push_back(wide(path));
    if (code == 'P') {
      std::string left, right;
      if (in >> std::quoted(left) >> std::quoted(right))
        pairCatalog[wide(path)] = {wide(left), wide(right)};
    }
    if (code == 'B' && in >> page >> std::quoted(title))
      bookmarks[wide(path)].push_back({wide(title), page});
  }
}
void Desk::store() {
  if (tests || home.empty())
    return;
  auto tmp = home / (uuid() + L".tmp");
  std::ofstream f(tmp, std::ios::binary);
  f << prefs.appearance << ' ' << prefs.size << ' ' << int(prefs.fit) << ' ' << prefs.sidebar << ' '
    << prefs.links << ' ' << prefs.updates << ' ' << std::quoted(utf8(prefs.family)) << '\n';
  f << "I " << std::quoted(prefs.rainbowIcon ? "rainbow" : "printShop") << '\n';
  // Append typed records so older settings files still load with restoration enabled.
  if (!prefs.reopen)
    previousSession = {};
  f << "S " << std::quoted(prefs.reopen ? "on" : "off") << ' ' << previousSession.collapsed << ' '
    << std::quoted(utf8(previousSession.workspaceId)) << '\n'
    << std::setprecision(17);
  for (auto &tab : previousSession.tabs) {
    const auto &v = tab.view;
    auto [x, y] = tab.offset.value_or(std::pair{0., 0.});
    f << "D " << std::quoted(utf8(tab.path)) << ' ' << tab.selected << ' ' << tab.sidebar << ' '
      << tab.side << ' ' << v.page << ' ' << int(v.fit) << ' ' << v.zoom << ' ' << v.rotation << ' '
      << v.continuous << ' ' << v.facing << ' ' << bool(tab.offset) << ' ' << x << ' ' << y << '\n';
  }
  for (auto &p : recent)
    f << "R " << std::quoted(utf8(p)) << '\n';
  for (auto &p : savedPairs)
    f << "T " << std::quoted(utf8(p)) << '\n';
  for (auto &p : savedPairs)
    if (pairCatalog.contains(p))
      f << "P " << std::quoted(utf8(p)) << ' ' << std::quoted(utf8(pairCatalog[p].first)) << ' '
        << std::quoted(utf8(pairCatalog[p].second)) << '\n';
  for (auto &[p, items] : bookmarks)
    for (auto &b : items)
      f << "B " << std::quoted(utf8(p)) << ' ' << b.page << ' ' << std::quoted(utf8(b.title))
        << '\n';
  f.close();
  if (!f ||
      !MoveFileExW(tmp.c_str(), (home / L"preferences.txt").c_str(), MOVEFILE_REPLACE_EXISTING))
    DeleteFileW(tmp.c_str());
}
void Desk::colors() {
  DWORD light = 1, n = sizeof(light);
  RegGetValueW(HKEY_CURRENT_USER,
               L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
               L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &light, &n);
  dark = prefs.appearance == 2 || (!prefs.appearance && !light);
  fg = dark ? RGB(242, 242, 242) : RGB(29, 30, 34);
  bg = dark ? RGB(32, 32, 32) : RGB(248, 248, 248);
  side = dark ? RGB(47, 47, 49) : RGB(240, 241, 243);
  canvas = dark ? 0x222224 : 0xe5e7ea;
  background = CreateSolidBrush(bg);
  panel = CreateSolidBrush(side);
  int dpi = main ? GetDpiForWindow(main) : GetDpiForSystem();
  font = CreateFontW(-MulDiv(prefs.size, dpi, 96), 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, 0,
                     0, CLEARTYPE_QUALITY, 0,
                     prefs.family == L"System" ? L"Segoe UI" : prefs.family.c_str());
  icons = CreateFontW(-MulDiv(16, dpi, 96), 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, 0, 0,
                      CLEARTYPE_QUALITY, 0, L"Segoe Fluent Icons");
}
void Desk::applyIcon(HWND window) const {
  auto set = [&](WPARAM kind, int metric) {
    int size = GetSystemMetricsForDpi(metric, GetDpiForWindow(window));
    auto icon = LoadImageW(instance, MAKEINTRESOURCEW(prefs.iconResource()), IMAGE_ICON, size, size,
                           LR_SHARED);
    if (icon)
      SendMessageW(window, WM_SETICON, kind, LPARAM(icon));
  };
  set(ICON_BIG, SM_CXICON);
  set(ICON_SMALL, SM_CXSMICON);
}
void Desk::appearance() {
  auto old = font, oi = icons;
  auto b = background, p = panel;
  colors();
  BOOL flag = dark;
  for (auto h : {main, other})
    if (h) {
      applyIcon(h);
      DwmSetWindowAttribute(h, DWMWA_USE_IMMERSIVE_DARK_MODE, &flag, sizeof(flag));
      menu(h);
      DrawMenuBar(h);
    }
  refreshInspector();
  SendMessageW(tabs, WM_SETFONT, WPARAM(font), TRUE);
  for (auto v : docs) {
    v->theme();
    if (v->visible)
      v->layout();
  }
  InvalidateRect(tabs, nullptr, TRUE);
  DeleteObject(old);
  DeleteObject(oi);
  DeleteObject(b);
  DeleteObject(p);
  arrange();
}
Desk::~Desk() {
  if (updater.joinable())
    updater.join();
  DeleteObject(font);
  DeleteObject(icons);
  DeleteObject(background);
  DeleteObject(panel);
}
