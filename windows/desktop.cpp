#include "viewer.h"
#include <shellapi.h>
#include <dwmapi.h>
#include <objbase.h>
#include <windowsx.h>

void item(HMENU m, int id, const wchar_t *s, bool enable, bool check) {
  AppendMenuW(m, MF_STRING | (enable ? MF_ENABLED : MF_GRAYED) | (check ? MF_CHECKED : 0), id, s);
}
namespace {
HMENU sub(HMENU parent, const wchar_t *name) {
  HMENU m = CreatePopupMenu();
  AppendMenuW(parent, MF_POPUP, UINT_PTR(m), name);
  return m;
}
void sep(HMENU m) {
  AppendMenuW(m, MF_SEPARATOR, 0, nullptr);
}
INT_PTR CALLBACK about(HWND h, UINT msg, WPARAM w, LPARAM iconResource) {
  if (msg == WM_INITDIALOG) {
    int size = MulDiv(76, GetDpiForWindow(h), 96);
    auto icon = LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(iconResource), IMAGE_ICON, size, size,
                           LR_SHARED);
    SendDlgItemMessageW(h, 60, STM_SETICON, WPARAM(icon), 0);
    LOGFONTW lf{};
    GetObjectW(HFONT(SendMessageW(h, WM_GETFONT, 0, 0)), sizeof(lf), &lf);
    lf.lfWeight = FW_BOLD;
    lf.lfHeight = -MulDiv(19, GetDpiForWindow(h), 96);
    SendDlgItemMessageW(h, 61, WM_SETFONT, WPARAM(CreateFontIndirectW(&lf)), TRUE);
    return TRUE;
  }
  if (msg == WM_DESTROY)
    DeleteObject(HFONT(SendDlgItemMessageW(h, 61, WM_GETFONT, 0, 0)));
  if (msg == WM_COMMAND && (LOWORD(w) == IDOK || LOWORD(w) == IDCANCEL)) {
    EndDialog(h, 0);
    return TRUE;
  }
  return FALSE;
}
struct PairPrompt {
  wstring title;
  std::vector<wstring> labels;
};
INT_PTR CALLBACK pairPrompt(HWND dialog, UINT msg, WPARAM w, LPARAM l) {
  if (msg == WM_INITDIALOG) {
    auto &prompt = *reinterpret_cast<const PairPrompt *>(l);
    SetDlgItemTextW(dialog, 80, prompt.title.c_str());
    auto combo = GetDlgItem(dialog, 81);
    for (auto &label : prompt.labels)
      SendMessageW(combo, CB_ADDSTRING, 0, LPARAM(label.c_str()));
    SendMessageW(combo, CB_SETCURSEL, 0, 0);
    SendMessageW(combo, CB_SETDROPPEDWIDTH, MulDiv(540, GetDpiForWindow(dialog), 96), 0);
    return TRUE;
  }
  if (msg == WM_COMMAND && LOWORD(w) == IDOK) {
    auto index = SendDlgItemMessageW(dialog, 81, CB_GETCURSEL, 0, 0);
    if (index != CB_ERR)
      EndDialog(dialog, index + 1);
    return TRUE;
  }
  if (msg == WM_CLOSE || (msg == WM_COMMAND && LOWORD(w) == IDCANCEL)) {
    EndDialog(dialog, 0);
    return TRUE;
  }
  return FALSE;
}
void topTheme(HWND h, bool dark) {
  BOOL flag = dark;
  DwmSetWindowAttribute(h, DWMWA_USE_IMMERSIVE_DARK_MODE, &flag, sizeof(flag));
  DragAcceptFiles(h, TRUE);
}
} // namespace
void Desk::menu(HWND h) {
  HMENU bar = CreateMenu();
  auto file = sub(bar, L"&File");
  item(file, Open, L"&Open\u2026\tCtrl+O");
  item(file, NewTab, L"New &Tab\tCtrl+T");
  auto rec = sub(file, L"Open &Recent");
  if (recent.empty())
    item(rec, 0, L"No Recent PDFs", false);
  for (int i = 0; i < int(recent.size()); ++i)
    item(rec, RecentBase + i, menuText(localName(recent[i])).c_str());
  sep(rec);
  item(rec, ClearRecent, L"Clear Menu", !recent.empty());
  sep(file);
  item(file, Save, L"&Save Copy\u2026\tCtrl+S");
  item(file, ClosePDF, L"&Close PDF\tCtrl+W");
  sep(file);
  item(file, Quit, L"E&xit\tAlt+F4");
  auto edit = sub(bar, L"&Edit");
  item(edit, Undo, L"&Undo\tCtrl+Z");
  item(edit, Redo, L"&Redo\tCtrl+Y");
  sep(edit);
  item(edit, Cut, L"Cu&t\tCtrl+X");
  item(edit, Copy, L"&Copy\tCtrl+C");
  item(edit, Paste, L"&Paste\tCtrl+V");
  item(edit, Paste, L"Paste and Match Style\tCtrl+Shift+V");
  item(edit, DeleteText, L"&Delete\tDel");
  item(edit, SelectAll, L"Select &All\tCtrl+A");
  item(edit, Deselect, L"Deselect\tCtrl+Shift+A");
  sep(edit);
  item(edit, CopyPage, L"Copy Page Text");
  item(edit, SearchSelection, L"Search Selection\tCtrl+E");
  item(edit, Browser, L"Search in Browser\u2026");
  sep(edit);
  item(edit, Find, L"&Find\u2026\tCtrl+F");
  item(edit, FindNext, L"Find Next\tF3");
  item(edit, FindPrev, L"Find Previous\tShift+F3");
  auto view = sub(bar, L"&View");
  item(view, ToggleSide, L"&Sidebar\tCtrl+Shift+S");
  item(view, FullScreen, L"Full Screen\tF11");
  sep(view);
  item(view, Larger, L"Zoom In\tCtrl++");
  item(view, Smaller, L"Zoom Out\tCtrl+-");
  item(view, Actual, L"Actual Size");
  item(view, Width, L"Fit Width");
  item(view, Fit, L"Fit Page\tCtrl+0");
  sep(view);
  item(view, Single, L"Single");
  item(view, Continuous, L"Continuous");
  item(view, Facing, L"Facing Pages");
  sep(view);
  item(view, RotLeft, L"Rotate Left\tCtrl+Shift+L");
  item(view, RotRight, L"Rotate Right\tCtrl+Shift+R");
  item(view, ResetRot, L"Reset Rotation");
  sep(view);
  item(view, Back, L"Back\tAlt+Left");
  item(view, Forward, L"Forward\tAlt+Right");
  item(view, Previous, L"Previous Page\tPage Up");
  item(view, Next, L"Next Page\tPage Down");
  item(view, FirstPage, L"First Page\tHome");
  item(view, LastPage, L"Last Page\tEnd");
  item(view, GoPage, L"Go to Page\u2026\tCtrl+G");
  auto marks = sub(bar, L"&Bookmarks");
  item(marks, AddBookmark, L"Add Bookmark\u2026\tCtrl+D");
  item(marks, RenameMark, L"Rename Bookmark\u2026\tF2");
  item(marks, DeleteMark, L"Delete Bookmark");
  auto note = sub(bar, L"&Annotate");
  item(note, Highlight, L"Highlight Selection\tCtrl+Shift+H");
  item(note, Note, L"Add Note\u2026\tCtrl+Shift+N");
  sep(note);
  item(note, EditNote, L"Edit Note\u2026");
  item(note, DeleteNote, L"Delete Annotation");
  auto tandemMenu = sub(bar, L"&Tandem");
  item(tandemMenu, Pair, L"Open Tandem\u2026");
  item(tandemMenu, OpenPair, L"Open Tandem File\u2026");
  auto pairs = sub(tandemMenu, L"Saved Tandems");
  if (savedPairs.empty())
    item(pairs, 0, L"No Saved Pairs", false);
  for (int i = 0; i < int(savedPairs.size()); ++i) {
    auto &paths = pairCatalog[savedPairs[i]];
    auto title = paths.first.empty() ? fs::path(savedPairs[i]).stem().wstring()
                                     : localName(paths.first) + L" + " + localName(paths.second);
    item(pairs, SavedBase + i, menuText(title).c_str());
  }
  sep(tandemMenu);
  item(tandemMenu, Split, L"Side by Side");
  item(tandemMenu, Separate, L"Separate Windows");
  item(tandemMenu, Collapse, L"Collapse / Restore Other Pane");
  item(tandemMenu, SwitchPane, L"Switch PDF\tCtrl+J");
  sep(tandemMenu);
  item(tandemMenu, LinkStart, L"Link Selected Passage");
  item(tandemMenu, LinkPage, L"Link This Page");
  item(tandemMenu, LinkFinish, L"Connect to Current Selection or Page");
  item(tandemMenu, CancelLink, L"Cancel Link\tEsc");
  item(tandemMenu, LinkBack, L"Back to Previous Passage\tCtrl+Alt+[");
  item(tandemMenu, LinkList, L"Links && Notes\u2026");
  sep(tandemMenu);
  item(tandemMenu, SavePair, L"Save Workspace As\u2026");
  item(tandemMenu, ExportPair, L"Export Tandem\u2026");
  item(tandemMenu, Unpair, L"Open PDFs Independently");
  auto win = sub(bar, L"&Window");
  item(win, Minimize, L"Minimize");
  item(win, Maximize, L"Maximize / Restore");
  item(win, TabBar, L"Show Tab Bar");
  sep(win);
  item(win, NextTab, L"Next Tab\tCtrl+Tab");
  item(win, PrevTab, L"Previous Tab\tCtrl+Shift+Tab");
  auto prefsMenu = sub(bar, L"&Settings");
  item(prefsMenu, Settings, L"&Settings\u2026\tCtrl+,");
  item(prefsMenu, Updates, L"Check for Updates\u2026");
  auto help = sub(bar, L"&Help");
  item(help, HelpKeys, L"Keyboard Shortcuts");
  item(help, About, L"About Ludicrous PDF");
  styleMenu(h, bar, true);
  auto old = GetMenu(h);
  SetMenu(h, bar);
  if (old)
    DestroyMenu(old);
}
bool Desk::canCloseTab() const {
  return active && !exiting && !exporting && !active->saving && !active->closing &&
         !active->checkingClose && (active->pages || active->loading || docs.size() > 1);
}
void Desk::menuState(HMENU m) {
  if (!active)
    return;
  auto &v = *active;
  auto &s = v.state;
  int f = s.flags;
  bool ok = v.pages && !v.loading, paired = partner(active) != nullptr,
       field = v.editControl(GetFocus()), has = !s.selection.text.empty() || !s.fieldText.empty();
  bool highlightable = s.selection.length && (f & 128);
  if (GetMenuItemCount(m) >= 3 && GetMenuItemID(m, GetMenuItemCount(m) - 1) == ClearRecent) {
    while (GetMenuItemCount(m) > 0)
      DeleteMenu(m, 0, MF_BYPOSITION);
    if (recent.empty())
      item(m, 0, L"No Recent PDFs", false);
    for (int i = 0; i < int(recent.size()); ++i)
      item(m, RecentBase + i, menuText(localName(recent[i])).c_str());
    sep(m);
    item(m, ClearRecent, L"Clear Menu", !recent.empty());
  }
  if (GetMenuItemID(m, 0) == AddBookmark) {
    while (GetMenuItemCount(m) > 3)
      DeleteMenu(m, 3, MF_BYPOSITION);
    auto &entries = bookmarks[v.path];
    if (!entries.empty())
      sep(m);
    for (int i = 0; i < int(entries.size()); ++i)
      item(m, BookmarkBase + i, menuText(entries[i].title).c_str());
  }
  for (int i = 0; i < GetMenuItemCount(m); ++i) {
    int id = GetMenuItemID(m, i);
    if (id <= 0)
      continue;
    bool en = true, check = false;
    switch (id) {
    case ClosePDF: {
      en = canCloseTab();
      wchar_t tab[] = L"&Close Tab\tCtrl+W", pdf[] = L"&Close PDF\tCtrl+W";
      MENUITEMINFOW label{sizeof(label)};
      label.fMask = MIIM_STRING;
      label.dwTypeData = v.pages || v.loading ? pdf : tab;
      SetMenuItemInfoW(m, i, TRUE, &label);
      break;
    }
    case Undo:
      en = field || s.undo;
      break;
    case Redo:
      en = field || s.redo;
      break;
    case Cut:
      en = field || ((f & 6) == 6);
      break;
    case Copy:
      en = field || has;
      break;
    case Paste:
      en = (field || (f & 2)) && IsClipboardFormatAvailable(CF_UNICODETEXT);
      break;
    case DeleteText:
      en = field || ((f & 34) == 34);
      break;
    case CopyPage:
      en = f & 64;
      break;
    case Browser:
    case SearchSelection:
      en = has;
      break;
    case Highlight:
    case Note:
      en = highlightable;
      break;
    case EditNote:
    case DeleteNote:
      en = v.annotation >= 0;
      break;
    case Back:
      en = !v.back.empty();
      break;
    case Forward:
      en = !v.forward.empty();
      break;
    case Previous:
    case Next:
      en = IsWindowEnabled(v.control(id));
      break;
    case FindNext:
    case FindPrev:
      en = v.findPanel()->resultCount() > 0;
      break;
    case Single:
    case Continuous:
      en = ok;
      check = (id == Continuous) == v.view.continuous;
      break;
    case Facing:
      en = ok;
      check = v.view.facing;
      break;
    case Width:
      en = ok;
      check = v.view.fit == FitMode::Width;
      break;
    case Fit:
      en = ok;
      check = v.view.fit == FitMode::Page;
      break;
    case Actual:
      en = ok;
      check = v.view.fit == FitMode::Manual && v.view.zoom == 1;
      break;
    case ToggleSide:
      check = v.sidebar || v.finding;
      break;
    case FullScreen:
      check = fullscreen;
      break;
    case TabBar:
      check = showTabs;
      break;
    case NextTab:
    case PrevTab:
      en = docs.size() > 1;
      break;
    case RenameMark:
    case DeleteMark:
      en = v.bookMode && TreeView_GetSelection(v.tree);
      break;
    case ClearRecent:
      en = !recent.empty();
      break;
    case LinkStart:
      en = paired && s.selection.length;
      break;
    case LinkFinish:
      en = paired && linking && linking->id != workspace.ids[index(active)];
      break;
    case CancelLink:
      en = bool(linking);
      break;
    case LinkBack:
      en = !trail.empty();
      break;
    case Split:
    case Separate:
      en = paired;
      check = paired && (id == Separate) == workspace.detached;
      break;
    case OtherFind:
    case BothFind:
      en = paired && (has || v.finding);
      break;
    case Pair:
    case OpenPair:
      en = !exporting;
      break;
    default:
      if (id >= Split && id <= CancelLink)
        en = paired && !exporting;
      else if (id == Save || id == AddBookmark || id == Find || id == SelectAll || id == Deselect ||
               id == Larger || id == Smaller || (id >= GoPage && id <= ResetRot) ||
               id == FirstPage || id == LastPage)
        en = ok;
    }
    EnableMenuItem(m, i, MF_BYPOSITION | (en ? MF_ENABLED : MF_GRAYED));
    CheckMenuItem(m, i, MF_BYPOSITION | (check ? MF_CHECKED : MF_UNCHECKED));
  }
}
Viewer *Desk::add(Viewer *v) {
  if (docs.size() >= 32) {
    MessageBoxW(main, L"Close a tab before opening another PDF.", product, MB_OK);
    return nullptr;
  }
  if (!v)
    v = new Viewer;
  docs.push_back(v);
  v->create(this);
  activate(v);
  refresh();
  arrange();
  return v;
}
void Desk::refresh() {
  if (!main || !active)
    return;
  bool redraw = IsWindowVisible(tabs);
  if (redraw)
    SendMessageW(tabs, WM_SETREDRAW, FALSE, 0);
  TabCtrl_DeleteAllItems(tabs);
  for (int i = 0; i < int(docs.size()); ++i) {
    auto v = docs[i];
    wstring name = v->path.empty() ? L"New Tab" : localName(v->path);
    if (v->state.dirty)
      name += L" *";
    TCITEMW t{};
    t.mask = TCIF_TEXT;
    t.pszText = name.data();
    TabCtrl_InsertItem(tabs, i, &t);
    if (v == active)
      TabCtrl_SetCurSel(tabs, i);
    if (v == active || v->frame() == other)
      SetWindowTextW(v->frame(),
                     v->path.empty() ? product : (name + L" \u2014 " + product).c_str());
  }
  if (redraw)
    SendMessageW(tabs, WM_SETREDRAW, TRUE, 0);
  InvalidateRect(tabs, nullptr, TRUE);
}
void Desk::activate(Viewer *v, bool focus) {
  if (!v || v->closing)
    return;
  bool change = v != active;
  if (change && active) {
    active->markIndex = -1;
    active->expandedActions = false;
  }
  if (change && collapsed && index(v) >= 0 && index(active) >= 0)
    collapsed = false;
  active = v;
  if (change) {
    arrange();
    refresh();
    if (pair[0])
      updatePair();
  }
  if (focus) {
    if (GetActiveWindow() != v->frame())
      SetActiveWindow(v->frame());
    SetFocus(v->window);
  }
}
void Desk::arrange() {
  if (!main || !active)
    return;
  RECT r{};
  GetClientRect(main, &r);
  bool paired = index(active) >= 0;
  bool show = showTabs || docs.size() > (paired ? 2 : 1);
  if (show)
    sizeTabs(r.right);
  int top = show ? MulDiv(38, GetDpiForWindow(main), 96) : 0;
  SetWindowPos(tabs, nullptr, 0, 0, r.right, top,
               SWP_NOZORDER | SWP_NOACTIVATE | (show ? SWP_SHOWWINDOW : SWP_HIDEWINDOW));
  for (auto v : docs) {
    bool second = v->frame() == other;
    bool visible = !v->closing && (v == active || (paired && index(v) >= 0 && !collapsed));
    if (second)
      ShowWindow(other, visible ? SW_SHOWNA : SW_HIDE);
    if (!visible) {
      v->activate(false);
      continue;
    }
    RECT area = r;
    if (second)
      GetClientRect(other, &area);
    int y = second ? 0 : top;
    bool half = paired && split && !collapsed;
    int x = half && v == pair[1] ? area.right / 2 : 0;
    int width = half ? area.right / 2 - 1 : area.right;
    SetWindowPos(v->window, nullptr, x, y, width, std::max(0, int(area.bottom) - y),
                 SWP_NOZORDER | SWP_NOACTIVATE);
    v->activate(!IsIconic(v->frame()));
  }
}
wstring Desk::chooseSavedPair(const fs::path &file) {
  std::vector<wstring> workspaces, partners;
  std::map<wstring, int> counts;
  for (auto &name : savedPairs) {
    auto entry = pairCatalog.find(name);
    if (entry == pairCatalog.end())
      continue;
    auto &[left, right] = entry->second;
    bool isLeft = !_wcsicmp(left.c_str(), file.c_str());
    if (!isLeft && _wcsicmp(right.c_str(), file.c_str()))
      continue;
    auto &partnerPath = isLeft ? right : left;
    if (partnerPath.empty())
      continue;
    workspaces.push_back(name);
    partners.push_back(partnerPath);
    ++counts[localName(partnerPath)];
  }
  if (partners.empty())
    return {};
  if (partners.size() == 1) {
    auto title = L"Reopen this PDF in Tandem with " + localName(partners.front()) + L"?";
    return MessageBoxW(main, title.c_str(), product, MB_YESNO) == IDYES ? workspaces.front() : wstring{};
  }
  PairPrompt prompt{L"Open " + file.filename().wstring() + L" with", {}};
  for (auto &path : partners) {
    auto label = localName(path);
    if (counts[label] > 1)
      label += L" \u2014 " + fs::path(path).parent_path().wstring();
    prompt.labels.push_back(label);
  }
  auto choice = DialogBoxParamW(instance, MAKEINTRESOURCEW(14), main, pairPrompt, LPARAM(&prompt));
  return choice > 0 && size_t(choice) <= workspaces.size() ? workspaces[choice - 1] : wstring{};
}
void Desk::open(wstring path, bool forceNew) {
  if (path.empty() || exiting)
    return;
  std::error_code ec;
  auto file = fs::absolute(path, ec).lexically_normal();
  if (ec)
    return;
  auto ext = file.extension().wstring();
  if (!_wcsicmp(ext.c_str(), L".tandem") || !_wcsicmp(ext.c_str(), L".tandempdf")) {
    importWorkspace(file);
    return;
  }
  if (!forceNew && !partner(active) && !tests) {
    auto selected = chooseSavedPair(file);
    if (!selected.empty()) {
      importWorkspace(selected);
      return;
    }
  }
  auto v = active;
  if (forceNew || !v || v->pages || v->loading)
    v = add();
  if (v)
    v->openFile(file.wstring());
}
void Desk::close(Viewer *v) {
  if (!v || v->closing)
    return;
  if (exporting || v->saving) {
    MessageBoxW(main, L"Wait for saving to finish before closing.", product, MB_OK);
    cancelExit();
    return;
  }
  if (v->checkingClose)
    return;
  v->checkingClose = true;
  EnableWindow(v->window, FALSE);
  if (index(v) >= 0)
    saveWorkspace();
  // Observe edits and commits already queued on the document thread.
  if (!v->engine.enqueue([this, v](Session &s) {
        bool dirty = s.doc && s.state().dirty;
        v->engine.deliver([this, v, dirty] { finishClose(v, dirty); });
      })) {
    EnableWindow(v->window, TRUE);
    v->checkingClose = false;
    cancelExit();
    v->status(L"Please retry closing when the document is ready.");
  }
}
void Desk::finishClose(Viewer *v, bool dirty) {
  v->checkingClose = false;
  EnableWindow(v->window, TRUE);
  if (dirty) {
    activate(v);
    int answer = MessageBoxW(
        v->frame(), L"Save a copy of your changes before closing?\n\nChoose No to discard changes.",
        product, MB_YESNOCANCEL | MB_ICONWARNING | MB_DEFBUTTON1);
    if (answer == IDYES) {
      v->save(true);
      return;
    }
    if (answer != IDNO) {
      cancelExit();
      return;
    }
  }
  if (auto peer = partner(v)) {
    bool follow = !exiting && index(active) >= 0;
    tandem(Unpair);
    if (follow)
      activate(peer);
  }
  v->closing = true;
  v->activate(false);
  v->engine.stop();
}
void Desk::closed(Viewer *v) {
  DestroyWindow(v->window);
  std::erase(docs, v);
  if (active == v)
    active = nullptr;
  if (v != initial)
    delete v;
  if (docs.empty()) {
    if (!exiting) {
      // Closing a document leaves a fresh reader. Only quitting closes the frame.
      add();
      return;
    }
    // Commit only once every save/discard prompt has succeeded.
    previousSession = std::move(exitSession);
    bool saved = store();
    if (update.installing && prefs.reopen && !saved)
      MessageBoxW(main, L"Could not save the reading session. The update was cancelled.", product,
                  MB_OK | MB_ICONERROR);
    else if (update.installing && !update.installer->launch())
      MessageBoxW(main, L"Could not start Setup. The current version is still installed.", product,
                  MB_OK | MB_ICONERROR);
    DestroyWindow(main);
    return;
  }
  if (!active)
    activate(docs.back());
  refresh();
  arrange();
  if (exiting)
    closeAll();
}
void Desk::cancelExit() {
  exiting = false;
  if (update.installing) {
    update.installing = false;
    update.installer.reset();
  }
}
void Desk::closeAll() {
  if (!update.installing)
    update.cancel = true;
  if (!exiting)
    captureSession();
  exiting = true;
  if (!docs.empty())
    close(docs.back());
}

void Desk::command(int id) {
  if (!active || active->closing || active->checkingClose)
    return;
  auto h = active->frame();
  if (id >= RecentBase && id < RecentBase + int(recent.size())) {
    open(recent[id - RecentBase]);
    return;
  }
  if (id >= SavedBase && id < SavedBase + int(savedPairs.size())) {
    importWorkspace(savedPairs[id - SavedBase]);
    return;
  }
  if (id >= BookmarkBase && id < BookmarkBase + int(bookmarks[active->path].size())) {
    active->navigate(bookmarks[active->path][id - BookmarkBase].page);
    return;
  }
  if ((id >= OpenPair && id <= CancelLink) || id == Pair || id == ClosePane ||
      (id >= LinkBase && id < SavedBase)) {
    tandem(id);
    return;
  }
  switch (id) {
  case NewTab:
    add();
    break;
  case ClosePDF:
    if (canCloseTab())
      close(active);
    break;
  case Quit:
    closeAll();
    break;
  case ClearRecent:
    recent.clear();
    store();
    menu(main);
    if (other)
      menu(other);
    break;
  case NextTab:
  case PrevTab: {
    auto n = int(docs.size());
    int i = int(std::find(docs.begin(), docs.end(), active) - docs.begin());
    activate(docs[(i + n + (id == NextTab ? 1 : -1)) % n]);
    break;
  }
  case TabBar:
    showTabs = !showTabs;
    arrange();
    break;
  case Minimize:
    ShowWindow(h, SW_MINIMIZE);
    break;
  case Maximize:
    ShowWindow(h, IsZoomed(h) ? SW_RESTORE : SW_MAXIMIZE);
    break;
  case FullScreen: {
    if (h != main)
      return;
    if (!fullscreen) {
      GetWindowPlacement(main, &saved);
      MONITORINFO info{sizeof(info)};
      GetMonitorInfoW(MonitorFromWindow(main, MONITOR_DEFAULTTONEAREST), &info);
      auto &r = info.rcMonitor;
      SetWindowLongPtrW(main, GWL_STYLE, GetWindowLongPtrW(main, GWL_STYLE) & ~WS_OVERLAPPEDWINDOW);
      SetWindowPos(main, HWND_TOP, r.left, r.top, r.right - r.left, r.bottom - r.top,
                   SWP_FRAMECHANGED);
    } else {
      SetWindowLongPtrW(main, GWL_STYLE, GetWindowLongPtrW(main, GWL_STYLE) | WS_OVERLAPPEDWINDOW);
      SetWindowPlacement(main, &saved);
      SetWindowPos(main, nullptr, 0, 0, 0, 0,
                   SWP_NOSIZE | SWP_NOMOVE | SWP_NOZORDER | SWP_FRAMECHANGED);
    }
    fullscreen = !fullscreen;
    break;
  }
  case Settings:
    settings();
    break;
  case Updates:
    checkUpdates(true);
    break;
  case About:
    DialogBoxParamW(instance, MAKEINTRESOURCEW(12), h, about, prefs.iconResource());
    break;
  case HelpKeys:
    MessageBoxW(h,
                L"Ctrl+T    New tab\nCtrl+W    Close PDF or tab\nCtrl+O    Open PDF or Tandem "
                L"file\nCtrl+S    Save a copy\nCtrl+G    Go to "
                L"page\nAlt+Left / Right    Navigation history\nCtrl+F    Find    \u00b7    F3    "
                L"Next result\nCtrl+D    Bookmark page\nCtrl+Shift+H    Highlight "
                L"selection\nCtrl+Shift+N    Add note\nCtrl+wheel    Zoom at pointer\nAlt+drag or "
                L"middle drag    Pan\nCtrl+J    Switch Tandem pane\nCtrl+,    Settings",
                product, MB_OK);
    break;
  default:
    active->command(id);
  }
}
LRESULT CALLBACK Desk::proc(HWND h, UINT m, WPARAM w, LPARAM l) {
  if (m == WM_NCCREATE)
    SetWindowLongPtrW(h, GWLP_USERDATA,
                      LONG_PTR(reinterpret_cast<CREATESTRUCTW *>(l)->lpCreateParams));
  auto app = reinterpret_cast<Desk *>(GetWindowLongPtrW(h, GWLP_USERDATA));
  if (!app)
    return DefWindowProcW(h, m, w, l);
  auto &a = *app;
  switch (m) {
  case WM_CREATE:
    a.applyIcon(h);
    return 0;
  case WM_COMMAND:
    a.command(LOWORD(w));
    return 0;
  case WM_MEASUREITEM: {
    auto &measure = *reinterpret_cast<MEASUREITEMSTRUCT *>(l);
    if (measure.CtlType != ODT_MENU || !measure.itemData)
      break;
    measure.itemWidth = WORD(measure.itemData >> 16);
    measure.itemHeight = WORD(measure.itemData >> 32);
    return TRUE;
  }
  case WM_DRAWITEM:
    if (a.drawMenu(h, *reinterpret_cast<DRAWITEMSTRUCT *>(l)))
      return TRUE;
    break;
  case WM_MENUCHAR: {
    HMENU menu = HMENU(l);
    for (int i = 0; i < GetMenuItemCount(menu); ++i) {
      wchar_t title[256]{};
      GetMenuStringW(menu, i, title, 256, MF_BYPOSITION);
      auto amp = wcschr(title, L'&');
      if (amp && amp[1] != L'&' && towupper(amp[1]) == towupper(LOWORD(w)))
        return MAKELRESULT(i, MNC_EXECUTE);
    }
    break;
  }
  case WM_INITMENUPOPUP:
    if (!HIWORD(l)) {
      a.menuState(HMENU(w));
      a.styleMenu(h, HMENU(w));
    }
    return 0;
  case WM_NOTIFY: {
    auto n = reinterpret_cast<NMHDR *>(l);
    if (n->hwndFrom == a.tabs && n->code == TCN_SELCHANGE) {
      auto i = TabCtrl_GetCurSel(a.tabs);
      if (i >= 0 && i < int(a.docs.size()))
        a.activate(a.docs[i]);
    }
    break;
  }
  case WM_ACTIVATE:
    if (LOWORD(w) != WA_INACTIVE && a.other && a.active) {
      if (h == a.other && a.pair[1])
        a.activate(a.pair[1], false);
      else if (h == a.main && a.active->frame() == a.other && a.pair[0])
        a.activate(a.pair[0], false);
    }
    break;
  case WM_SIZE:
    a.arrange();
    return 0;
  case WM_GETMINMAXINFO:
    reinterpret_cast<MINMAXINFO *>(l)->ptMinTrackSize = {MulDiv(440, GetDpiForWindow(h), 96), 300};
    return 0;
  case WM_DPICHANGED: {
    auto r = *reinterpret_cast<RECT *>(l);
    SetWindowPos(h, nullptr, r.left, r.top, r.right - r.left, r.bottom - r.top,
                 SWP_NOZORDER | SWP_NOACTIVATE);
    a.appearance();
    return 0;
  }
  case WM_SETTINGCHANGE:
    if (a.main && !a.prefs.appearance)
      a.appearance();
    break;
  case WM_DROPFILES: {
    auto drop = HDROP(w);
    UINT count = std::min(32u, DragQueryFileW(drop, 0xffffffff, nullptr, 0));
    for (UINT i = 0; i < count; ++i) {
      wstring p(32768, 0);
      p.resize(DragQueryFileW(drop, i, p.data(), DWORD(p.size())));
      a.open(p);
    }
    DragFinish(drop);
    return 0;
  }
  case WM_TIMER:
    if (w == 23)
      a.checkUpdates(false);
    return 0;
  case updateProgress:
    if (a.update.progress)
      SendDlgItemMessageW(a.update.progress, 82, PBM_SETPOS, w, 0);
    return 0;
  case updateResult:
    a.updateFinished();
    return 0;
  case WM_CLOSE:
    if (h == a.other)
      a.tandem(Split);
    else
      a.closeAll();
    return 0;
  case paneClosed:
    a.closed(reinterpret_cast<Viewer *>(l));
    return 0;
  case WM_DESTROY:
    if (h == a.main) {
      a.update.cancel = true;
      PostQuitMessage(0);
    }
    return 0;
  }
  return DefWindowProcW(h, m, w, l);
}
int Desk::run(Viewer *v, HINSTANCE inst, int show, const wchar_t *path) {
  initial = v;
  instance = inst;
  tests = v->testing;
  if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED)))
    return 1;
  INITCOMMONCONTROLSEX controls{sizeof(controls), ICC_STANDARD_CLASSES | ICC_PROGRESS_CLASS |
                                                      ICC_TREEVIEW_CLASSES | ICC_TAB_CLASSES |
                                                      ICC_WIN95_CLASSES};
  InitCommonControlsEx(&controls);
  read();
  colors();
  WNDCLASSW wc{};
  wc.hInstance = inst;
  wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
  wc.hIcon = LoadIconW(inst, MAKEINTRESOURCEW(1));
  wc.lpfnWndProc = Viewer::paneProc;
  wc.style = CS_DBLCLKS;
  wc.lpszClassName = L"LudicrousPage";
  RegisterClassW(&wc);
  wc.lpfnWndProc = Viewer::windowProc;
  wc.lpszClassName = L"LudicrousReader";
  RegisterClassW(&wc);
  wc.lpfnWndProc = proc;
  wc.lpszClassName = L"LudicrousPDF";
  wc.hbrBackground = GetSysColorBrush(COLOR_BTNFACE);
  RegisterClassW(&wc);
  RECT work{};
  SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
  int dpi = GetDpiForSystem(),
      width = std::min<int>(MulDiv(tests ? 1024 : 1220, dpi, 96), work.right - work.left);
  int height = std::min<int>(MulDiv(tests ? 956 : 890, dpi, 96), work.bottom - work.top);
  main =
      CreateWindowExW(0, wc.lpszClassName, product, WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
                      (work.left + work.right - width) / 2, (work.top + work.bottom - height) / 2,
                      width, height, nullptr, nullptr, inst, this);
  if (!main)
    return 1;
  // Start the single PDFium thread before creating menus and reader controls.
  // An existing Tandem catalog may require a user choice before opening.
  bool early = false;
  if (path && savedPairs.empty() && !_wcsicmp(fs::path(path).extension().c_str(), L".pdf")) {
    std::error_code ec;
    auto file = fs::absolute(path, ec);
    if (!ec) {
      early = true;
      v->loading = true;
      v->opening = file.lexically_normal().wstring();
      v->engine.start(nullptr);
      v->engine.open(v->opening);
    }
  }
  menu(main);
  topTheme(main, dark);
  tabs = CreateWindowExW(0, WC_TABCONTROLW, L"",
                         WS_CHILD | WS_TABSTOP | WS_CLIPCHILDREN | TCS_FOCUSNEVER | TCS_FIXEDWIDTH |
                             TCS_BUTTONS | TCS_FLATBUTTONS,
                         0, 0, 0, 0, main, nullptr, inst, nullptr);
  SendMessageW(tabs, WM_SETFONT, WPARAM(font), TRUE);
  setupTabs();
  add(v);
  ShowWindow(main, show);
  arrange();
  if (tests) {
    // Keep the milestone's render viewport for comparisons after chrome changes.
    RECT client{};
    GetClientRect(v->pane, &client);
    width += MulDiv(1466, dpi, 144) + v->dip(48) - client.right;
    height += MulDiv(1201, dpi, 144) + v->dip(48) - client.bottom;
    SetWindowPos(main, nullptr, 0, 0, width, height, SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOMOVE);
  }
  if (path && !early)
    open(path);
  else if (!path && prefs.reopen && !previousSession.tabs.empty())
    restoreSession();
  updateTimer();
  if (prefs.updates && !tests)
    checkUpdates(false);
  MSG msg{};
  while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
    if (update.progress && (msg.hwnd == update.progress || IsChild(update.progress, msg.hwnd))) {
      if (!IsDialogMessageW(update.progress, &msg)) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
      }
      continue;
    }
    if (inspector && (msg.hwnd == inspector || IsChild(inspector, msg.hwnd))) {
      if (!IsDialogMessageW(inspector, &msg)) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
      }
      continue;
    }
    if (msg.message == WM_MOUSEACTIVATE || msg.message == WM_LBUTTONDOWN ||
        msg.message == WM_RBUTTONDOWN || msg.message == WM_KEYDOWN) {
      for (auto d : docs)
        if (d->window == msg.hwnd || IsChild(d->window, msg.hwnd)) {
          activate(d, false);
          break;
        }
    }
    if (active && !active->checkingClose &&
        (msg.message == WM_KEYDOWN || msg.message == WM_SYSKEYDOWN) &&
        active->key(msg.hwnd, UINT(msg.wParam), GetKeyState(VK_CONTROL) < 0,
                    GetKeyState(VK_MENU) < 0, GetKeyState(VK_SHIFT) < 0))
      continue;
    if (active && msg.message == WM_KEYDOWN && msg.wParam == VK_TAB &&
        IsDialogMessageW(active->window, &msg))
      continue;
    TranslateMessage(&msg);
    DispatchMessageW(&msg);
  }
  Engine::join();
  CoUninitialize();
  return int(msg.wParam);
}
