#include "viewer.h"
#include <dxgi1_4.h>
#include <psapi.h>
#include <dwmapi.h>
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <string>

using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;
using Microsoft::WRL::ComPtr;
double ms(Clock::duration d) {
  return std::chrono::duration<double, std::milli>(d).count();
}

#define CHECK(expr)                                                                                \
  do {                                                                                             \
    if (!(expr)) {                                                                                 \
      std::fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #expr);                                 \
      std::exit(2);                                                                                \
    }                                                                                              \
  } while (0)

struct Snapshot {
  Clock::time_point when = Clock::now();
  double cpu, ui;
  SIZE_T working, peak, bytes;
  DWORD handles;
  Snapshot() {
    auto process = GetCurrentProcess();
    FILETIME created, exited, kernel, user;
    CHECK(GetProcessTimes(process, &created, &exited, &kernel, &user));
    auto ticks = [](FILETIME t) { return (uint64_t(t.dwHighDateTime) << 32) + t.dwLowDateTime; };
    cpu = (ticks(kernel) + ticks(user)) / 10000.0;
    CHECK(GetThreadTimes(GetCurrentThread(), &created, &exited, &kernel, &user));
    ui = (ticks(kernel) + ticks(user)) / 10000.0;
    PROCESS_MEMORY_COUNTERS_EX counters{};
    CHECK(GetProcessMemoryInfo(process, (PROCESS_MEMORY_COUNTERS *)&counters, sizeof(counters)));
    working = counters.WorkingSetSize;
    peak = counters.PeakWorkingSetSize;
    bytes = counters.PrivateUsage;
    CHECK(GetProcessHandleCount(process, &handles));
  }
};

// Exercise the same window procedures, control notifications, engine and
// Direct2D presentation as the shipped entry point. Only this test owns a timer.
struct DesktopTest {
  Viewer v;
  wchar_t **args;
  bool profile, done = false;
  int step = 0;
  UINT_PTR timer = 0;
  Clock::time_point start, previous;
  double worst = 0;
  std::vector<double> latencies;
  SIZE_T peakPrivate = 0;
  uint64_t peakGPU = 0;
  ComPtr<IDXGIAdapter3> adapter;
  Snapshot baseline;
  std::thread closer;

  void snapshot(const char *label, bool interval = false) {
    Snapshot now;
    peakPrivate = std::max(peakPrivate, now.bytes);
    DXGI_QUERY_VIDEO_MEMORY_INFO mem{};
    if (adapter &&
        SUCCEEDED(adapter->QueryVideoMemoryInfo(0, DXGI_MEMORY_SEGMENT_GROUP_LOCAL, &mem)))
      peakGPU = std::max<uint64_t>(peakGPU, mem.CurrentUsage);
    if (!label)
      return;
    constexpr double mb = 1048576;
    std::printf("%s WS=%.1f peakWS=%.1f private=%.1f peakPrivate=%.1f localGPU=%.1f "
                "peakGPU=%.1f MiB handles=%lu pixels=%zu discarded=%u",
                label, now.working / mb, now.peak / mb, now.bytes / mb, peakPrivate / mb,
                mem.CurrentUsage / mb, peakGPU / mb, now.handles,
                v.image ? v.image->bytes() / 4 : 0, v.coalesced + v.engine.discarded());
    std::printf(" renders=%u", v.engine.renders());
    if (interval)
      std::printf(" %.2fs cpu=%.3f%%", ms(now.when - baseline.when) / 1000,
                  100 * (now.cpu - baseline.cpu) / ms(now.when - baseline.when));
    std::printf(" UI=%.2fms paints=%u\n", now.ui - baseline.ui, v.paints);
    baseline = now;
  }

  void key(UINT code, bool ctrl = false, bool alt = false, bool shift = false) {
    CHECK(v.key(v.window, code, ctrl, alt, shift));
  }
  void enter(int number) {
    key('G', true);
    CHECK(!v.key(v.edit, VK_RIGHT, false, false, false));
    CHECK(!v.key(v.edit, VK_LEFT, false, true, false));
    SetDlgItemInt(v.window, Page, number, FALSE);
    CHECK(v.key(v.edit, VK_RETURN, false, false, false));
  }
  void resize(int w, int h) {
    SetWindowPos(v.frame(), nullptr, 0, 0, w, h, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
  }

  // Read the actual composed window, including child HWNDs, without relying
  // on desktop coordinates, the foreground window or the source BGRA buffer.
  void pixels(int number) {
    CHECK(v.view.page == number - 1);
    CHECK(v.image && v.image->page == number - 1 && v.image->serial == v.view.serial);
    DwmFlush();
    CHECK(GetDlgItemInt(v.window, Page, nullptr, FALSE) == number);
    RECT r{};
    GetClientRect(v.window, &r);
    POINT p{};
    MapWindowPoints(v.pane, v.window, &p, 1);
    HDC dc = GetDC(v.window);
    HDC copy = CreateCompatibleDC(dc);
    auto bmp = CreateCompatibleBitmap(dc, r.right, r.bottom);
    auto old = SelectObject(copy, bmp);
    CHECK(PrintWindow(v.window, copy, PW_CLIENTONLY | PW_RENDERFULLCONTENT));
    int x = r.right / 2, y = (r.bottom + p.y) / 2;
    COLORREF center = GetPixel(copy, x, y);
    COLORREF margin = GetPixel(copy, 4, y);
    SelectObject(copy, old);
    DeleteObject(bmp);
    DeleteDC(copy);
    ReleaseDC(v.window, dc);
    std::printf("page %d center=%06lx margin=%06lx\n", number, center, margin);
    CHECK(margin == RGB(229, 231, 234));
    CHECK(std::abs(int(GetRValue(center)) - number * 255 / 13) <= 2);
    CHECK(std::abs(int(GetGValue(center)) - 64) <= 2);
    CHECK(std::abs(int(GetBValue(center)) - 191) <= 2);
  }
  void closeDuringRender() {
    KillTimer(nullptr, timer);
    done = true;
    closer = std::thread([this] {
      auto deadline = Clock::now() + 5s;
      while (!v.engine.rendering() && Clock::now() < deadline)
        Sleep(1);
      CHECK(v.engine.rendering());
      CHECK(PostMessageW(v.frame(), WM_CLOSE, 0, 0));
    });
    for (int i = 0; i < 14; ++i)
      key(VK_ADD, true);
    key(VK_RIGHT);
  }
  void smoke() {
    wchar_t message[200]{};
    GetDlgItemTextW(v.window, Status, message, 200);
    switch (step++) {
    case 0:
      CHECK(v.pages == 2 && v.image && v.image->width > 100);
      key(VK_SPACE);
      break;
    case 1:
      CHECK(v.view.page == 1);
      key(VK_SPACE, false, false, true);
      break;
    case 2:
      CHECK(v.view.page == 0);
      v.openFile(args[2]);
      resize(804, 625);
      resize(920, 740);
      break;
    case 3:
      CHECK(v.pages == 12 && v.back.empty());
      pixels(1);
      enter(3);
      break;
    case 4:
      pixels(3);
      enter(10);
      break;
    case 5:
      pixels(10);
      key(VK_LEFT, false, true);
      break;
    case 6:
      pixels(3);
      resize(860, 684);
      key(VK_ADD, true);
      break;
    case 7:
      CHECK(v.view.fit == FitMode::Manual && !v.forward.empty());
      key('0', true);
      key(VK_RIGHT, false, true);
      break;
    case 8:
      pixels(10);
      key(VK_OEM_4, true);
      break;
    case 9:
      pixels(3);
      key(VK_OEM_6, true);
      break;
    case 10:
      pixels(10);
      key(VK_LEFT, false, true);
      break;
    case 11:
      pixels(3);
      enter(7);
      break;
    case 12:
      pixels(7);
      CHECK(v.forward.empty());
      key(VK_RIGHT, false, true);
      CHECK(v.view.page == 6);
      v.openFile(args[3]);
      break;
    case 13:
      CHECK(wcsstr(message, L"Could not open"));
      CHECK(v.view.page == 6 && v.pages == 12);
      v.openFile(args[4]);
      break;
    case 14:
      CHECK(wcsstr(message, L"Password-protected"));
      CHECK(v.view.page == 6 && v.pages == 12);
      for (int i = 0; i < 80; ++i)
        key(i % 2 ? VK_LEFT : VK_RIGHT);
      enter(11);
      break;
    case 15:
      CHECK(v.coalesced + v.engine.discarded() > 0);
      pixels(11);
      v.discardTarget();
      InvalidateRect(v.pane, nullptr, FALSE);
      UpdateWindow(v.pane);
      pixels(11);
      ShowWindow(v.frame(), SW_MINIMIZE);
      CHECK(!v.image && !v.bitmap);
      ShowWindow(v.frame(), SW_RESTORE);
      break;
    case 16:
      pixels(11);
      closeDuringRender();
      break;
    }
  }

  bool features = false, selectionReady = false, review = false;
  unsigned beforeSelection = 0;
  Viewer *peer = nullptr;
  bool tabs = false;
  HWND originalFrame = nullptr;
  int cycles = 0;
  void checkTandemPicker(Desk &a) {
    a.savedPairs = {L"recent", L"unrelated", L"older"};
    a.pairCatalog = {{L"recent", {args[1], L"C:\\West\\map.pdf"}},
                     {L"unrelated", {L"other.pdf", L"guide.pdf"}},
                     {L"older", {L"C:\\East\\map.pdf", args[1]}}};
    CHECK(a.chooseSavedPair(L"unknown.pdf").empty());
    step = 90;
    CHECK(a.chooseSavedPair(args[1]) == L"older");
    step = 91;
    CHECK(a.chooseSavedPair(args[1]).empty());
    step = 0;
    a.savedPairs.clear();
    a.pairCatalog.clear();
    std::puts("PASS selecting a saved companion, duplicate names and This PDF Only");
  }
  void tabsStep() {
    if (step == 90 || step == 91) {
      auto dialog = GetActiveWindow();
      auto combo = GetDlgItem(dialog, 81);
      if (!combo)
        return;
      CHECK(SendMessageW(combo, CB_GETCOUNT, 0, 0) == 2);
      CHECK(SendMessageW(combo, CB_GETCURSEL, 0, 0) == 0);
      wchar_t label[128]{};
      SendMessageW(combo, CB_GETLBTEXT, 1, LPARAM(label));
      CHECK(wcsstr(label, L"East"));
      SendMessageW(combo, CB_SETCURSEL, 1, 0);
      SendMessageW(dialog, WM_COMMAND, step == 90 ? IDOK : IDCANCEL, 0);
      return;
    }
    auto &a = *v.desk;
    if (!originalFrame)
      originalFrame = a.main;
    CHECK(a.main == originalFrame && IsWindowVisible(a.main) && !a.exiting);
    auto active = a.active;
    CHECK(active);
    if (active->checkingClose || active->closing)
      return;
    CHECK(active->visible && IsWindowEnabled(active->window));
    CHECK(TabCtrl_GetItemCount(a.tabs) == int(a.docs.size()));
    CHECK(a.docs.at(TabCtrl_GetCurSel(a.tabs)) == active);
    auto shortcut = [&](UINT key) {
      // Route through the same Ctrl handler even when an edit control has focus.
      auto source = GetFocus();
      if (!source || !IsChild(active->window, source))
        source = active->window;
      CHECK(active->key(source, key, true, false, false));
    };
    auto ready = [&] { return active->image && active->painted == active->view.serial; };
    switch (step) {
    case 0:
      CHECK(a.docs.size() == 1 && !active->pages);
      if (!cycles) {
        RECT button{};
        GetClientRect(active->control(OpenCenter), &button);
        CHECK(button.right == active->dip(200) && button.bottom == active->dip(60));
        SendMessageW(active->pane, WM_LBUTTONDOWN, MK_LBUTTON, MAKELPARAM(8, 8));
        SendMessageW(active->pane, WM_LBUTTONUP, 0, MAKELPARAM(8, 8));
        CHECK(!active->loading && !active->pages);
        checkTandemPicker(a);
      }
      shortcut('T');
      break;
    case 1: {
      CHECK(a.docs.size() == 2 && active != &v && !active->pages);
      auto file = GetSubMenu(GetMenu(a.main), 0);
      a.menuState(file);
      CHECK((GetMenuState(file, ClosePDF, MF_BYCOMMAND) & (MF_DISABLED | MF_GRAYED)) == 0);
      shortcut('W');
      CHECK(active->checkingClose);
      break;
    }
    case 2:
      CHECK(a.docs.size() == 1 && active == &v);
      if (++cycles < 10) {
        step = 0;
        return;
      }
      std::puts("PASS repeated Ctrl+T and Ctrl+W from an empty reader");
      a.open(args[1]);
      break;
    case 3:
      if (!ready())
        return;
      v.navigate(7);
      break;
    case 4:
      if (!ready())
        return;
      CHECK(v.view.page == 7);
      v.command(GoPage);
      shortcut('T');
      break;
    case 5:
      CHECK(a.docs.size() == 2 && !active->pages && !v.image);
      shortcut('W');
      break;
    case 6:
      CHECK(a.docs.size() == 1 && active == &v && v.view.page == 7);
      if (!ready())
        return;
      shortcut('T');
      break;
    case 7:
      CHECK(a.docs.size() == 2 && !active->pages);
      a.open(args[2]);
      break;
    case 8:
      if (!ready())
        return;
      CHECK(active->pages == 2 && active != &v);
      active->command(Find);
      shortcut('W');
      break;
    case 9:
      CHECK(a.docs.size() == 1 && active == &v && active->view.page == 7);
      if (!ready())
        return;
      shortcut('W');
      break;
    case 10:
      CHECK(a.docs.size() == 1 && !active->pages && active->path.empty());
      CHECK(IsWindowVisible(active->control(OpenCenter)));
      peer = active;
      CHECK(!a.canCloseTab());
      shortcut('W');
      break;
    case 11:
      CHECK(a.docs.size() == 1 && active == peer && !active->pages);
      shortcut('T');
      break;
    case 12:
      CHECK(a.docs.size() == 2 && active != peer);
      a.open(args[2]);
      CHECK(active->loading);
      shortcut('W');
      CHECK(active->checkingClose);
      break;
    case 13:
      CHECK(a.docs.size() == 1 && active == peer && !active->pages);
      a.open(args[2]);
      break;
    case 14:
      if (!ready())
        return;
      CHECK(active->pages == 2 && active == peer);
      shortcut('W');
      break;
    case 15:
      CHECK(a.docs.size() == 1 && !active->pages && IsWindowVisible(active->control(OpenCenter)));
      std::puts("PASS Ctrl+W retains the previous page and keeps the last reader usable");
      KillTimer(nullptr, timer);
      done = true;
      CHECK(PostMessageW(a.main, WM_CLOSE, 0, 0));
      return;
    }
    ++step;
  }

  int sessionStage = -1;
  void sessionStep() {
    auto &a = *v.desk;
    auto ready = [](Viewer *p) {
      return p && !p->loading && p->image && p->painted == p->view.serial;
    };
    auto finish = [&] {
      KillTimer(nullptr, timer);
      done = true;
      a.closeAll();
    };
    CHECK(!a.prefs.updates);
    if (sessionStage == 3) {
      CHECK(!a.prefs.reopen && a.previousSession.tabs.empty());
      CHECK(a.docs.size() == 1 && !v.loading && !v.pages && v.path.empty());
      finish();
      return;
    }
    if (sessionStage == 2 && step == 1) {
      auto dialog = GetActiveWindow();
      if (!dialog || !GetDlgItem(dialog, 62))
        return;
      CHECK(IsDlgButtonChecked(dialog, 62) == BST_CHECKED);
      ++step;
      SendDlgItemMessageW(dialog, 62, BM_CLICK, 0, 0);
      SendDlgItemMessageW(dialog, IDOK, BM_CLICK, 0, 0);
      return;
    }
    CHECK(a.prefs.reopen);
    if (sessionStage == 0) {
      if (!ready(a.active))
        return;
      switch (step) {
      case 0:
        v.navigate(7);
        v.command(RotRight);
        v.command(Continuous);
        v.command(Facing);
        v.command(Actual);
        v.command(Larger);
        v.command(ToggleSide);
        break;
      case 1:
        CHECK(v.sidebar && v.view.page == 7);
        a.open((a.home / L"left.pdf").wstring(), true);
        break;
      case 2:
        a.tandem(Pair);
        peer = a.pair[1];
        CHECK(peer);
        peer->openFile((a.home / L"right.pdf").wstring());
        break;
      case 3:
        if (!ready(peer) || !ready(a.pair[0]))
          return;
        peer->navigate(1);
        break;
      case 4:
        if (!ready(peer) || !ready(a.pair[0]))
          return;
        a.activate(a.pair[0]);
        a.tandem(LinkPage);
        a.tandem(LinkFinish);
        CHECK(a.workspace.marks.size() == 1 && a.active == peer);
        finish();
        return;
      }
      std::printf("Prepared session step %d\n", step++);
      return;
    }
    if (a.docs.size() != (sessionStage == 1 ? 3 : 2))
      return;
    for (auto d : a.docs)
      if (!d->pages || d->loading)
        return;
    CHECK(v.path == args[1] && v.view.page == 7 && v.sidebar);
    CHECK(v.view.rotation == 1 && v.view.facing && v.view.continuous);
    CHECK(v.view.fit == FitMode::Manual && v.view.zoom == 1.25);
    CHECK(a.docs[1]->path == (a.home / L"left.pdf").wstring());
    if (sessionStage == 1 && !step) {
      CHECK(a.pair[0] == a.docs[1] && a.pair[1] == a.docs[2]);
      CHECK(a.active == a.pair[1] && a.active->view.page == 1);
      if (!ready(a.pair[0]) || !ready(a.pair[1]))
        return;
      CHECK(!v.image && !v.visible && a.workspace.marks.size() == 1);
      a.activate(&v);
      ++step;
      return;
    }
    CHECK(a.active == &v);
    if (!ready(&v))
      return;
    CHECK(v.offsetX == 0);
    if (sessionStage == 2) {
      CHECK(!a.pair[0] && !a.pair[1]);
      ++step;
      a.settings();
      CHECK(!a.prefs.reopen && a.previousSession.tabs.empty());
    }
    finish();
  }

  void featuresStep() {
    auto &a = *v.desk;
    fs::path folder(args[5]);
    auto package = folder / L"pair.tandempdf";
    auto copy = folder / L"character.pdf";
    auto ready = [](Viewer *p) {
      return p && !p->loading && p->image && p->painted == p->view.serial;
    };
    auto point = [&](double x, double y) {
      return POINT{LONG(v.surface.left + v.image->x + x * v.image->displayWidth),
                   LONG(v.surface.top + y * v.image->displayHeight)};
    };
    auto next = [&] { std::printf("Completed desktop step %d\n", step++); };
    switch (step) {
    case 0: {
      if (!ready(&v))
        return;
      CHECK(GetMenuItemCount(GetMenu(a.main)) == 9);
      // Use an isolated store, never the signed-in user's preferences.
      Desk prefs;
      prefs.home = folder;
      CHECK(!prefs.prefs.rainbowIcon && prefs.prefs.iconResource() == 1);
      CHECK(prefs.prefs.size == 13 && prefs.prefs.fit == FitMode::Width && prefs.prefs.sidebar &&
            prefs.prefs.links && prefs.prefs.updates && prefs.prefs.reopen);
      prefs.prefs = {2, 20, L"Segoe UI", FitMode::Manual, false, false, false, false};
      prefs.prefs.rainbowIcon = true;
      prefs.bookmarks[v.path].push_back({L"Saved \u96ea", 1});
      prefs.savedPairs = {L"Pair"};
      prefs.pairCatalog[L"Pair"] = {L"Left", L"Right"};
      prefs.store();
      Desk restored;
      restored.home = folder;
      restored.read();
      auto &opt = restored.prefs;
      CHECK(opt.appearance == 2 && opt.size == 20 && opt.family == L"Segoe UI" &&
            opt.fit == FitMode::Manual && !opt.sidebar && !opt.links && !opt.updates &&
            !opt.reopen);
      CHECK(restored.bookmarks[v.path].at(0).title == L"Saved \u96ea" &&
            restored.pairCatalog[L"Pair"].second == L"Right");
      CHECK(GetClassLongPtrW(a.main, GCLP_HICON));
      CHECK(opt.rainbowIcon && opt.iconResource() == 2);
      auto plaid = SendMessageW(a.main, WM_GETICON, ICON_BIG, 0);
      CHECK(plaid);
      a.prefs.rainbowIcon = true;
      a.applyIcon(a.main);
      auto rainbow = SendMessageW(a.main, WM_GETICON, ICON_BIG, 0);
      CHECK(rainbow && rainbow != plaid);
      a.prefs.rainbowIcon = false;
      a.applyIcon(a.main);
      CHECK(SendMessageW(a.main, WM_GETICON, ICON_BIG, 0) == plaid);
      v.command(ToggleSide);
      auto first = TreeView_GetRoot(v.tree);
      CHECK(first);
      CHECK(!TreeView_GetChild(v.tree, first));
      CHECK(TreeView_Expand(v.tree, first, TVE_EXPAND) && TreeView_GetChild(v.tree, first));
      v.command(ToggleSide);
      POINT p = point(80. / 612, 155. / 792);
      v.pointer(1, p, 0);
      v.pointer(2, p, 0);
      next();
      break;
    }
    case 1:
      if (v.waitingFocus)
        return;
      CHECK(v.state.flags & 2);
      key('A', true);
      next();
      break;
    case 2:
      if (!(v.state.flags & 4))
        return;
      // The saved CharacterName must be exactly Z after both deletion paths.
      for (wchar_t ch : std::wstring(L"ZABC"))
        SendMessageW(v.window, WM_CHAR, ch, 0);
      SendMessageW(v.window, WM_CHAR, VK_BACK, 0);
      key(VK_LEFT, false, false, true);
      key(VK_LEFT, false, false, true);
      key(VK_DELETE);
      v.action(Deselect);
      next();
      break;
    case 3:
      if (v.dirtyPending || !v.state.dirty || (v.state.flags & 1))
        return;
      key('W', true);
      CHECK(v.checkingClose);
      step = 60;
      break;
    case 62:
    case 60: {
      // The timer also runs inside the save confirmation dialog.
      auto prompt = GetActiveWindow();
      if (!prompt || GetWindow(prompt, GW_OWNER) != a.main || !GetDlgItem(prompt, IDYES) ||
          !GetDlgItem(prompt, IDNO) || !GetDlgItem(prompt, IDCANCEL))
        return;
      step = step == 60 ? 61 : 63;
      SendDlgItemMessageW(prompt, IDCANCEL, BM_CLICK, 0, 0);
      break;
    }
    case 61: {
      CHECK(!a.exiting && !v.closing && !v.checkingClose && v.state.dirty && a.active == &v);
      std::puts("PASS cancelling Ctrl+W retains unsaved form changes");
      a.update.installer = std::make_unique<updates::Installer>();
      a.update.worker = std::thread([] {});
      a.update.downloading = a.update.success = a.update.completed = true;
      step = 62;
      a.updateFinished();
      CHECK(a.exiting && a.update.installing && v.checkingClose);
      break;
    }
    case 63: {
      CHECK(!a.exiting && !a.update.installing && !a.update.installer && v.state.dirty &&
            !v.closing && !v.checkingClose && a.active == &v);
      std::puts("PASS cancelling an update preserves unsaved edits and disarms Setup");
      key('T', true);
      CHECK(v.view.suspended && !v.image);
      a.activate(&v);
      a.prefs.appearance = 2;
      a.appearance();
      MENUINFO menu{sizeof(menu), MIM_BACKGROUND};
      CHECK(GetMenuInfo(GetMenu(a.main), &menu) && menu.hbrBack == a.background);
      RECT tab{};
      CHECK(TabCtrl_GetItemRect(a.tabs, 1, &tab));
      auto pos = MAKELPARAM(tab.right - v.dip(16), (tab.top + tab.bottom) / 2);
      SendMessageW(a.tabs, WM_LBUTTONDOWN, MK_LBUTTON, pos);
      SendMessageW(a.tabs, WM_LBUTTONUP, 0, pos);
      CHECK(a.active == &v && a.docs[1]->checkingClose);
      step = 30;
      break;
    }
    case 30:
      if (a.docs.size() != 1 || !ready(&v))
        return;
      CHECK(v.state.dirty);
      v.saveTo(copy.wstring());
      step = 4;
      break;
    case 4:
      if (v.saving)
        return;
      CHECK(!v.state.dirty && fs::exists(copy));
      v.find(true, L"SPELLBOOK");
      CHECK(!IsWindowVisible(v.control(ScopeThis)));
      next();
      break;
    case 5:
      if (v.hits.empty())
        return;
      v.match(0);
      CHECK(v.destination && v.destination->page == 1);
      next();
      break;
    case 6:
      if (!ready(&v))
        return;
      CHECK(v.image->page == 1 && v.hitIndex == 0);
      v.find(false);
      v.openFile(args[2]);
      next();
      break;
    case 7: {
      if (!ready(&v))
        return;
      CHECK(v.pages == 12);
      beforeSelection = v.engine.renders();
      auto p = point(75. / 600, 178. / 800);
      v.pointer(6, p, 0);
      v.pointer(2, p, 0);
      next();
      break;
    }
    case 8:
      if (!v.state.selection.length)
        return;
      CHECK(v.state.selection.text == L"Page" && v.engine.renders() == beforeSelection);
      v.highlight(L"Windows test note");
      next();
      break;
    case 9:
      if (!v.state.dirty || v.image->annotations.empty())
        return;
      CHECK(v.state.undo);
      v.action(Undo);
      next();
      break;
    case 10:
      if (!v.state.redo || !v.image->annotations.empty())
        return;
      v.action(Redo);
      next();
      break;
    case 11:
      if (v.image->annotations.empty())
        return;
      v.saveTo((folder / L"annotated.pdf").wstring());
      next();
      break;
    case 12:
      if (v.saving)
        return;
      CHECK(!v.state.dirty);
      v.command(RotRight);
      v.command(Continuous);
      v.command(Facing);
      next();
      break;
    case 13:
      if (!ready(&v))
        return;
      CHECK(v.view.rotation == 1 && v.view.facing && v.view.continuous &&
            !v.image->adjacent.empty());
      a.command(NewTab);
      CHECK(v.view.suspended && !v.image);
      a.close(a.active);
      next();
      break;
    case 14:
      if (a.docs.size() != 1 || !ready(&v))
        return;
      a.tandem(Pair);
      peer = a.partner(&v);
      CHECK(peer);
      peer->openFile(args[1]);
      next();
      break;
    case 15:
      if (!ready(peer) || !ready(&v))
        return;
      CHECK(peer->view.paired && v.view.paired && v.image->bytes() <= 16000000 &&
            peer->image->bytes() <= 16000000);
      a.activate(&v);
      CHECK(!IsWindowVisible(v.control(LinkButton)));
      v.find(true, L"SPELLBOOK");
      for (int id : {ScopeThis, ScopeOther, ScopeBoth})
        CHECK(IsWindowVisible(v.control(id)));
      step = 40;
      break;
    case 40:
      if (v.pendingScans)
        return;
      CHECK(v.resultCount() == 0 && labelText(v.control(FindStatus)) == L"No results");
      SendMessageW(v.control(ScopeOther), BM_CLICK, 0, 0);
      next();
      break;
    case 41:
      if (v.pendingScans || !ready(peer))
        return;
      CHECK(v.finding && !peer->finding && v.hits.empty() && v.resultCount() > 0);
      CHECK(peer->destination && peer->view.page == 1 && a.active == peer);
      SetWindowTextW(v.search, L"page");
      SendMessageW(v.control(ScopeBoth), BM_CLICK, 0, 0);
      a.activate(&v);
      a.tandem(Collapse);
      CHECK(a.collapsed && v.pausedSearch && !v.pendingScans);
      a.tandem(Collapse);
      CHECK(!a.collapsed && !v.pausedSearch && v.pendingScans == 2);
      next();
      break;
    case 42:
      if (v.pendingScans)
        return;
      CHECK(v.scope == 2 && v.hits.size() == 12 && !peer->hits.empty());
      CHECK(v.resultCount() == SendMessageW(v.list, LB_GETCOUNT, 0, 0));
      CHECK(v.hitIndex == SendMessageW(v.list, LB_GETCURSEL, 0, 0));
      v.match(0);
      CHECK(a.active == &v && v.destination);
      v.command(FindPrev);
      CHECK(a.active == peer && peer->destination);
      peer->command(FindNext);
      CHECK(a.active == &v && v.hitIndex == 0);
      CheckDlgButton(v.window, MatchCase, BST_CHECKED);
      v.scan();
      v.command(ScopeThis);
      next();
      break;
    case 43:
      if (v.pendingScans)
        return;
      CHECK(v.resultCount() == 0 && peer->hits.empty());
      v.find(false);
      v.command(Single);
      v.command(Facing);
      v.command(ResetRot);
      v.navigate(1);
      peer->navigate(1);
      next();
      break;
    case 44: {
      if (!ready(&v) || !ready(peer))
        return;
      auto p = point(75. / 600, 178. / 800);
      v.pointer(6, p, 0);
      v.pointer(2, p, 0);
      next();
      break;
    }
    case 45: {
      if (v.state.selection.text != L"Page")
        return;
      CHECK(IsWindowVisible(v.control(SelectionLink)) && IsWindowVisible(v.control(MoreActions)));
      v.command(MoreActions);
      CHECK(IsWindowVisible(v.control(SelectionFind)));
      v.command(SelectionLink);
      CHECK(a.linking && a.active == peer && IsWindowVisible(peer->control(ConnectHere)));
      CHECK(labelText(peer->control(ConnectHere)) == L"Link to This Page");
      ShowWindow(a.main, SW_RESTORE);
      resize(v.dip(1024), v.dip(770));
      RECT confirm{}, zoom{}, overlap{};
      CHECK(GetWindowRect(peer->control(ConnectHere), &confirm));
      CHECK(IsWindowVisible(peer->control(Larger)));
      for (int id : {Smaller, ZoomValue, Larger, FitValue, Flow, Facing}) {
        if (!IsWindowVisible(peer->control(id)))
          continue;
        CHECK(GetWindowRect(peer->control(id), &zoom));
        CHECK(!IntersectRect(&overlap, &confirm, &zoom));
      }
      peer->command(ConnectHere);
      CHECK(a.workspace.marks.size() == 1 && a.workspace.marks.front().target);
      CHECK(!a.linking && IsWindowVisible(v.control(LinkButton)) &&
            !IsWindowVisible(peer->control(ConnectHere)));
      a.activate(&v);
      next();
      break;
    }
    case 46: {
      if (!ready(&v))
        return;
      auto p = point(75. / 600, 178. / 800);
      v.pointer(1, p, 0);
      CHECK(IsWindowVisible(v.control(JumpLink)) &&
            labelText(v.control(JumpLink)) == L"Jump to link (p.2)");
      CHECK(IsWindowVisible(v.control(RemoveLink)) &&
            labelText(v.control(RemoveLink)) == L"Delete link");
      v.command(JumpLink);
      CHECK(a.active == peer && peer->view.page == 1);
      a.tandem(LinkBack);
      CHECK(a.active == &v && v.view.page == 1);
      next();
      break;
    }
    case 47: {
      if (!ready(&v))
        return;
      auto p = point(75. / 600, 178. / 800);
      v.pointer(1, p, MK_CONTROL);
      CHECK(a.active == peer);
      a.tandem(LinkList);
      CHECK(a.inspector && IsWindowVisible(a.inspector));
      CHECK(SendDlgItemMessageW(a.inspector, 70, LB_GETCOUNT, 0, 0) == 1);
      SendDlgItemMessageW(a.inspector, 70, LB_SETCURSEL, 0, 0);
      SendMessageW(a.inspector, WM_COMMAND, MAKEWPARAM(70, LBN_DBLCLK), 0);
      CHECK(a.active == &v);
      a.activate(&v);
      v.pointer(1, p, 0);
      v.command(RemoveLink);
      CHECK(a.workspace.marks.empty() && !IsWindowVisible(v.control(LinkButton)));
      CHECK(SendDlgItemMessageW(a.inspector, 70, LB_GETCOUNT, 0, 0) == 0);
      SendMessageW(a.inspector, WM_CLOSE, 0, 0);
      CHECK(!a.inspector);
      a.tandem(LinkPage);
      peer->key(peer->window, VK_ESCAPE, false, false, false);
      CHECK(!a.linking && !IsWindowVisible(peer->control(ConnectHere)));
      a.activate(&v);
      v.command(RotRight);
      v.command(Continuous);
      v.command(Facing);
      next();
      break;
    }
    case 48:
      if (!ready(&v))
        return;
      a.tandem(LinkPage);
      a.tandem(LinkFinish);
      step = 15;
      CHECK(a.workspace.marks.size() == 1 && a.workspace.marks.front().target);
      a.saveWorkspace(folder / L"pair.tandem");
      a.saveWorkspace(package, true);
      next();
      break;
    case 16:
      if (a.exporting)
        return;
      CHECK(fs::exists(package / L"manifest.tandem"));
      a.importWorkspace(package);
      next();
      break;
    case 17:
      if (a.pair[0] == &v || !ready(a.pair[0]) || !ready(a.pair[1]))
        return;
      CHECK(a.workspace.marks.size() == 1 && a.pair[0]->view.rotation == 1);
      a.tandem(Separate);
      CHECK(a.other && a.pair[1]->frame() == a.other);
      a.tandem(Split);
      CHECK(!a.other && a.pair[1]->frame() == a.main);
      // The partner must win over an unrelated, more recently opened tab.
      peer = a.pair[0];
      a.add();
      a.activate(a.pair[1]);
      CHECK(a.active->key(a.active->window, 'W', true, false, false));
      next();
      break;
    case 18:
      if (a.docs.size() != 4 || !ready(peer))
        return;
      CHECK(a.active == peer && !a.pair[0] && !a.pair[1] && !peer->view.paired);
      CHECK(peer->view.rotation == 1 && peer->visible);
      a.close(a.docs.back()); // Remove the unrelated empty tab.
      next();
      break;
    case 19:
      if (a.docs.size() != 3)
        return;
      a.close(peer);
      next();
      break;
    case 20:
      if (a.docs.size() != 2)
        return;
      a.activate(&v);
      a.tandem(Pair);
      peer = a.partner(&v);
      CHECK(peer);
      peer->openFile(args[1]);
      next();
      break;
    case 21:
      if (!ready(peer) || !ready(&v))
        return;
      a.tandem(Separate);
      a.activate(&v);
      a.command(ClosePDF);
      next();
      break;
    case 22:
      if (a.docs.size() != 2 || !ready(peer))
        return;
      CHECK(!a.other && !a.pair[0] && a.active == peer && !peer->view.paired);
      a.close(a.docs.front());
      next();
      break;
    case 23:
      if (a.docs.size() != 1 || !ready(peer))
        return;
      CHECK(peer->key(peer->window, 'W', true, false, false));
      next();
      break;
    case 24:
      if (!a.active || a.active->pages)
        return;
      CHECK(a.docs.size() == 1 && a.active->path.empty() && IsWindowVisible(a.main));
      a.command(ClosePDF);
      CHECK(!a.active->checkingClose);
      std::puts("PASS closing either Tandem side, retaining the partner and closing the last PDF");
      next();
      KillTimer(nullptr, timer);
      done = true;
      a.closeAll();
      break;
    }
  }

  void measure() {
    if (step < 2) {
      std::printf("%d pages dpi=%u viewport=%dx%d %s=%.2fms\n", v.pages, v.dpi, v.view.width,
                  v.view.height, step ? "reopen" : "startup", ms(v.paintedAt - start));
      if (!step++) {
        worst = 0;
        CHECK(v.pages >= 2);
        start = Clock::now();
        v.openFile(args[1]);
        return;
      }
    } else if (step <= 20) {
      latencies.push_back(ms(v.paintedAt - start));
    }
    if (step < 20) {
      int jumps[] = {v.pages / 2 + 1, v.pages, 1};
      int number = v.pages == 2 ? 2 - (step % 2) : jumps[(step - 2) % 3];
      start = Clock::now();
      enter(number);
      ++step;
      return;
    }
    switch (step++) {
    case 20:
      std::sort(latencies.begin(), latencies.end());
      std::printf("18 jumps median=%.2fms p95=%.2fms\n", (latencies[8] + latencies[9]) / 2,
                  latencies.back());
      for (int i = 0; i < 80; ++i)
        key(i % 2 ? VK_LEFT : VK_RIGHT);
      for (int i = 0; i < 14; ++i)
        key(VK_ADD, true);
      break;
    case 21:
      CHECK(v.view.zoom == 5 && v.image->bytes() <= 32000000);
      CHECK(v.image->scale >= 4.99 * v.view.dpiScale);
      snapshot("500%");
      key('0', true);
      break;
    case 22:
      std::printf("worst active UI timer gap=%.2fms\n", worst);
      snapshot("fit");
      waitForIdle(2500);
      break;
    case 23:
      snapshot("settling", true);
      waitForIdle();
      break;
    case 24:
      snapshot("idle", true);
      ShowWindow(v.frame(), SW_MINIMIZE);
      waitForIdle();
      break;
    case 25:
      snapshot("minimized", true);
      CHECK(!v.image);
      ShowWindow(v.frame(), SW_RESTORE);
      waitForIdle(10);
      start = Clock::now();
      v.command(Continuous);
      break;
    case 26:
      CHECK(v.image->adjacent.size() < 12 && v.image->bytes() <= 32000000);
      std::printf("continuous %.2fms tiles=%zu\n", ms(v.paintedAt - start),
                  1 + v.image->adjacent.size());
      snapshot("continuous");
      start = Clock::now();
      v.command(Facing);
      break;
    case 27:
      CHECK(v.image->adjacent.size() < 12 && v.image->bytes() <= 32000000);
      std::printf("continuous facing %.2fms tiles=%zu\n", ms(v.paintedAt - start),
                  1 + v.image->adjacent.size());
      snapshot("facing");
      beforeSelection = v.engine.renders();
      v.action(SelectAll);
      v.engine.enqueue([this](Session &) { v.engine.deliver([this] { selectionReady = true; }); });
      break;
    case 28:
      if (!selectionReady) {
        --step;
        return;
      }
      CHECK(beforeSelection == v.engine.renders());
      std::puts("text selection: 0 additional renders");
      start = Clock::now();
      v.find(true, L"page");
      break;
    case 29:
      if (v.pendingScans) {
        --step;
        return;
      }
      std::printf("search %.2fms hits=%d\n", ms(Clock::now() - start), v.resultCount());
      snapshot("search");
      v.find(false);
      KillTimer(nullptr, timer);
      done = true;
      PostMessageW(v.frame(), WM_CLOSE, 0, 0);
      break;
    }
  }

  static void CALLBACK tick(HWND, UINT, UINT_PTR, DWORD);
  void waitForIdle(UINT timeout = 8000) {
    KillTimer(nullptr, timer);
    timer = SetTimer(nullptr, 0, timeout, tick);
    CHECK(timer);
  }
  int run(int argc, wchar_t **argv) {
    v.testing = true;
    args = argv;
    profile = argc == 2;
    features = argc == 6;
    review = argc == 4 && wstring(argv[3]) == L"--review";
    if (argc == 4 && wstring(argv[3]).starts_with(L"--session")) {
      sessionStage = _wtoi(argv[3] + 9);
      CHECK(sessionStage >= 0 && sessionStage <= 3);
    }
    tabs = argc == 4 && wstring(argv[3]) == L"--tabs";
    CHECK(profile || features || review || tabs || sessionStage >= 0 || argc == 5);
    if (profile) {
      ComPtr<IDXGIFactory1> factory;
      ComPtr<IDXGIAdapter1> first;
      if (SUCCEEDED(CreateDXGIFactory1(IID_PPV_ARGS(&factory))) &&
          SUCCEEDED(factory->EnumAdapters1(0, &first)))
        first.As(&adapter);
      MEMORYSTATUSEX memory{sizeof(memory)};
      GlobalMemoryStatusEx(&memory);
      std::printf("RAM %.2f GiB DXGI counters=%d\n", memory.ullTotalPhys / 1073741824.0,
                  adapter.Get() != nullptr);
    }
    timer = SetTimer(nullptr, 0, 10, tick);
    CHECK(timer);
    start = previous = Clock::now();
    int result;
    if (sessionStage >= 0) {
      Desk app;
      app.home = args[2];
      CHECK(!app.home.empty() && fs::exists(app.home / L"session-test-only"));
      v.testing = false;
      result = app.run(&v, GetModuleHandleW(nullptr), SW_SHOWNORMAL,
                       sessionStage == 0 ? args[1] : nullptr);
    } else
      result = v.run(GetModuleHandleW(nullptr), SW_SHOWNORMAL, tabs ? nullptr : args[1]);
    if (closer.joinable())
      closer.join();
    CHECK(done && result == 0);
    std::puts("PASS clean shutdown");
    return result;
  }
};

static DesktopTest test;
void CALLBACK DesktopTest::tick(HWND, UINT, UINT_PTR id, DWORD) {
  if (test.done || id != test.timer || !test.v.window)
    return;
  auto now = Clock::now();
  test.worst = std::max(test.worst, ms(now - test.previous));
  test.previous = now;
  if (test.tabs) {
    test.tabsStep();
    return;
  }
  // Optional interactive inspection, isolated from local settings and history.
  if (test.sessionStage >= 0) {
    test.sessionStep();
    return;
  }
  if (test.review) {
    auto &v = test.v;
    auto &a = *v.desk;
    if (!v.image || v.loading)
      return;
    if (!test.peer) {
      a.prefs.appearance = 2;
      a.appearance();
      a.tandem(Pair);
      test.peer = a.partner(&v);
      test.peer->openFile(test.args[2]);
    } else if (test.peer->image) {
      KillTimer(nullptr, test.timer);
      test.done = true;
      a.activate(&v);
      v.find(true, L"page", 2);
    }
    return;
  }
  if (test.features) {
    test.featuresStep();
    return;
  }
  if (test.profile && test.step < 23)
    test.snapshot(nullptr);
  if (test.v.loading ||
      (!test.v.view.suspended && (!test.v.image || test.v.painted != test.v.view.serial)))
    return;
  if (test.profile)
    test.measure();
  else
    test.smoke();
}

int wmain(int argc, wchar_t **argv) {
  setvbuf(stdout, nullptr, _IONBF, 0);
  return test.run(argc, argv);
}
