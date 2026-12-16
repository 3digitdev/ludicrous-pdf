#include "viewer.h"
#include <windowsx.h>
#include <shellapi.h>
#include <uxtheme.h>
#include <cmath>
#include <utility>

namespace {
struct Tool {
  int id;
  const wchar_t *text;
  const wchar_t *glyph;
};
constexpr Tool tools[] = {{LinkButton, L"Page Links \u2022 Drag to move", L"\ue71b"},
                          {ToggleSide, L"Sidebar", L"\ue8a0"},
                          {Pair, L"Start Tandem mode", L"\ue89f"},
                          {Previous, L"Previous page", L"\ue76b"},
                          {Next, L"Next page", L"\ue76c"},
                          {Find, L"Find (Ctrl+F)", L"\ue721"},
                          {AddBookmark, L"Add bookmark (Ctrl+D)", L"\ue734"},
                          {Save, L"Save copy (Ctrl+S)", L"\ue74e"},
                          {Smaller, L"Zoom out", L"\ue71f"},
                          {Larger, L"Zoom in", L"\ue8a3"},
                          {Facing, L"Facing pages", L"\ue89f"},
                          {FindPrev, L"Previous match", L"\ue70e"},
                          {FindNext, L"Next match", L"\ue70d"},
                          {FinishSearch, L"Close search", L"\ue711"},
                          {ClosePane, L"Collapse or restore pane", L"\ue73f"}};
const wchar_t *glyph(int id) {
  for (auto &t : tools)
    if (t.id == id)
      return t.glyph;
  return nullptr;
}
void remember(std::deque<int> &h, int p) {
  if (h.size() == 256)
    h.pop_front();
  h.push_back(p);
}
LRESULT CALLBACK moveLink(HWND h, UINT m, WPARAM w, LPARAM l, UINT_PTR, DWORD_PTR data) {
  auto &v = *reinterpret_cast<Viewer *>(data);
  if (m == WM_LBUTTONDOWN) {
    v.movingLink = false;
    v.linkOrigin = {GET_X_LPARAM(l), GET_Y_LPARAM(l)};
  }
  if (m == WM_MOUSEMOVE && (w & MK_LBUTTON) && GetCapture() == h) {
    int dx = GET_X_LPARAM(l) - v.linkOrigin.x, dy = GET_Y_LPARAM(l) - v.linkOrigin.y;
    if (v.movingLink || std::abs(dx) > v.dip(4) || std::abs(dy) > v.dip(4)) {
      v.movingLink = true;
      RECT r{};
      GetWindowRect(h, &r);
      v.linkPosition = {r.left + dx, r.top + dy};
      ScreenToClient(v.window, &v.linkPosition);
      v.linkPosition.x = std::max(0L, v.linkPosition.x);
      v.placeLinkButton();
      return 0;
    }
  }
  if (m == WM_LBUTTONUP && v.movingLink) {
    SendMessageW(h, WM_CANCELMODE, 0, 0);
    v.movingLink = false;
    return 0;
  }
  return DefSubclassProc(h, m, w, l);
}
void drawButton(Viewer &v, DRAWITEMSTRUCT &d) {
  auto &app = *v.desk;
  auto id = d.CtlID;
  bool hot = d.itemState & (ODS_SELECTED | ODS_HOTLIGHT);
  bool selected = (id >= ScopeThis && id <= ScopeBoth && int(id) - ScopeThis == v.scope) ||
                  (id == Contents && !v.bookMode) || (id == Marks && v.bookMode) ||
                  (id == Facing && v.view.facing) || id == OpenCenter ||
                  (id == LinkButton && (app.linking || v.state.selection.length));
  auto g = glyph(id);
  bool segment = id == Contents || id == Marks || (id >= ScopeThis && id <= ScopeBoth);
  auto text = labelText(d.hwndItem);
  auto fill = selected  ? GetSysColor(COLOR_HIGHLIGHT)
              : hot     ? (app.dark ? RGB(75, 75, 76) : RGB(219, 224, 230))
              : segment ? app.side
                        : app.bg;
  auto rect = d.rcItem;
  FillRect(d.hDC, &rect, segment ? app.panel : app.background);
  if (id == ConnectHere)
    fill = RGB(0, 0, 0);
  auto brush = CreateSolidBrush(fill);
  auto old = SelectObject(d.hDC, brush);
  auto outline = id == ConnectHere ? CreatePen(PS_SOLID, v.dip(2), RGB(255, 255, 255)) : nullptr;
  auto pen = SelectObject(d.hDC, outline ? HGDIOBJ(outline) : GetStockObject(NULL_PEN));
  int radius = v.dip(id == ConnectHere ? 52 : id == LinkButton ? 24 : 9);
  RoundRect(d.hDC, 1, 1, rect.right, rect.bottom, radius, radius);
  SelectObject(d.hDC, old);
  SelectObject(d.hDC, pen);
  DeleteObject(brush);
  if (outline)
    DeleteObject(outline);
  SetBkMode(d.hDC, TRANSPARENT);
  SetTextColor(d.hDC, d.itemState & ODS_DISABLED ? GetSysColor(COLOR_GRAYTEXT)
                      : selected                 ? GetSysColor(COLOR_HIGHLIGHTTEXT)
                                                 : app.fg);
  if (id == ConnectHere)
    SetTextColor(d.hDC, RGB(255, 255, 255));
  old = SelectObject(d.hDC, g ? app.icons : app.font);
  if (id == FitValue || id == Flow) {
    // The dropdown arrow is an icon, independent of the text baseline.
    int x = rect.right - v.dip(14), y = (rect.top + rect.bottom) / 2;
    int dx = v.dip(4), dy = v.dip(2);
    auto arrow = CreatePen(PS_SOLID, std::max(1, v.dip(1)), GetTextColor(d.hDC));
    auto previous = SelectObject(d.hDC, arrow);
    MoveToEx(d.hDC, x - dx, y - dy, nullptr);
    LineTo(d.hDC, x, y + dy);
    LineTo(d.hDC, x + dx + 1, y - dy - 1);
    SelectObject(d.hDC, previous);
    DeleteObject(arrow);
    rect.left += v.dip(5);
    rect.right -= v.dip(22);
  }
  DrawTextW(d.hDC, g ? g : text.c_str(), -1, &rect,
            DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
  SelectObject(d.hDC, old);
  if (d.itemState & ODS_FOCUS)
    DrawFocusRect(d.hDC, &rect);
}
} // namespace
Viewer &Viewer::from(HWND h) {
  return *reinterpret_cast<Viewer *>(GetWindowLongPtrW(h, GWLP_USERDATA));
}
int Viewer::run(HINSTANCE i, int show, const wchar_t *file) {
  Desk app;
  return app.run(this, i, show, file);
}
void Viewer::create(Desk *app) {
  desk = app;
  sidebar = app->prefs.sidebar;
  view.fit = app->prefs.fit;
  D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, factory.GetAddressOf());
  CreateWindowExW(WS_EX_CONTROLPARENT, L"LudicrousReader", L"", WS_CHILD | WS_CLIPCHILDREN, 0, 0, 0,
                  0, app->main, nullptr, app->instance, this);
  engine.onOpen = [this](OpenResult o) { opened(std::move(o)); };
  engine.onFrame = [this](Frame f) { receive(std::move(f)); };
  engine.onState = [this](SnapshotState s) { refreshState(std::move(s)); };
  engine.onNavigate = [this](int p) {
    if (!loading)
      navigate(p);
  };
  engine.onAlert = [this](wstring t) {
    if (visible)
      MessageBoxW(frame(), t.c_str(), L"PDF message", MB_OK);
  };
  engine.start(window);
  if (loading)
    status(L"Opening PDF\u2026");
}
void Viewer::createControls() {
  dpi = GetDpiForWindow(window);
  tips = CreateWindowExW(WS_EX_TOPMOST, TOOLTIPS_CLASSW, nullptr,
                         WS_POPUP | TTS_ALWAYSTIP | TTS_NOPREFIX, CW_USEDEFAULT, 0, CW_USEDEFAULT,
                         0, window, nullptr, nullptr, nullptr);
  auto child = [&](int id, const wchar_t *name, const wchar_t *text, DWORD style) {
    return CreateWindowExW(0, name, text, WS_CHILD | style, 0, 0, 0, 0, window, HMENU(INT_PTR(id)),
                           nullptr, id == Pane ? this : nullptr);
  };
  auto button = [&](int id, const wchar_t *text) {
    return child(id, L"BUTTON", text, WS_TABSTOP | BS_OWNERDRAW | BS_NOTIFY | WS_CLIPSIBLINGS);
  };
  for (auto &t : tools) {
    auto h = button(t.id, t.text);
    TOOLINFOW info{sizeof(info)};
    info.hwnd = window;
    info.uFlags = TTF_IDISHWND | TTF_SUBCLASS;
    info.uId = UINT_PTR(h);
    info.lpszText = const_cast<wchar_t *>(t.text);
    SendMessageW(tips, TTM_ADDTOOLW, 0, LPARAM(&info));
  }
  SetWindowSubclass(control(LinkButton), moveLink, 1, DWORD_PTR(this));
  button(ConnectHere, L"Link to This Page");
  button(SelectionLink, L"Tandem Link");
  button(MoreActions, L"\u2022\u2022\u2022");
  button(SelectionCopy, L"Copy");
  button(SelectionFind, L"Find in Other PDF");
  button(JumpLink, L"Jump to link");
  button(RemoveLink, L"Delete link");
  child(Horizontal, L"SCROLLBAR", L"Horizontal scroll", SBS_HORZ);
  child(Vertical, L"SCROLLBAR", L"Vertical scroll", SBS_VERT);
  button(ScopeThis, L"This PDF");
  button(ScopeOther, L"Other PDF");
  button(ScopeBoth, L"Both");
  button(Contents, L"Contents");
  button(Marks, L"Bookmarks");
  button(OpenCenter, L"Open PDF\u2026");
  button(FitValue, L"Fit Page");
  button(Flow, L"Single");
  button(ZoomValue, L"100%");
  child(Caption, L"STATIC", product, SS_CENTERIMAGE | SS_ENDELLIPSIS | SS_NOPREFIX);
  child(Total, L"STATIC", L"", SS_CENTERIMAGE | SS_CENTER);
  child(Status, L"STATIC", L"", SS_CENTERIMAGE | SS_CENTER | SS_NOTIFY);
  child(FindStatus, L"STATIC", L"", SS_CENTERIMAGE);
  edit = child(Page, L"EDIT", L"", WS_TABSTOP | ES_NUMBER | ES_CENTER | ES_AUTOHSCROLL);
  SendMessageW(edit, EM_SETLIMITTEXT, 10, 0);
  tree =
      child(Tree, WC_TREEVIEWW, L"Contents",
            TVS_HASBUTTONS | TVS_LINESATROOT | TVS_SHOWSELALWAYS | TVS_FULLROWSELECT | WS_TABSTOP);
  search = child(Query, L"EDIT", L"", WS_TABSTOP | ES_AUTOHSCROLL | WS_BORDER);
  SendMessageW(search, EM_SETCUEBANNER, TRUE, LPARAM(L"Find in document"));
  SendMessageW(search, EM_SETLIMITTEXT, 512, 0);
  child(MatchCase, L"BUTTON", L"Match Case", BS_AUTOCHECKBOX | WS_TABSTOP);
  list = child(Results, L"LISTBOX", L"",
               LBS_NOTIFY | LBS_OWNERDRAWFIXED | LBS_NODATA | LBS_NOINTEGRALHEIGHT | WS_VSCROLL |
                   WS_TABSTOP);
  pane = child(Pane, L"LudicrousPage", L"PDF page", WS_VISIBLE | WS_CLIPSIBLINGS);
  GESTURECONFIG pinch{GID_ZOOM, GC_ZOOM, 0};
  SetGestureConfig(pane, 0, 1, &pinch, sizeof(pinch));
  theme();
  updateButtons();
}
void Viewer::theme() {
  dpi = GetDpiForWindow(window);
  for (int i = Open; i <= FindStatus; ++i)
    if (auto h = control(i))
      SendMessageW(h, WM_SETFONT, WPARAM(desk->font), TRUE);
  TreeView_SetBkColor(tree, desk->side);
  TreeView_SetTextColor(tree, desk->fg);
  TreeView_SetItemHeight(tree, dip(std::max(28, desk->prefs.size + 10)));
  SetWindowTheme(list, desk->dark ? L"DarkMode_Explorer" : L"Explorer", nullptr);
  SetWindowTheme(tree, desk->dark ? L"DarkMode_Explorer" : L"Explorer", nullptr);
  SetWindowTheme(control(MatchCase), desk->dark ? L"DarkMode_Explorer" : L"Explorer", nullptr);
  RedrawWindow(window, nullptr, nullptr, RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN);
}
void Viewer::layout() {
  if (!pane)
    return;
  RECT r{};
  GetClientRect(window, &r);
  int w = MulDiv(r.right, 96, dpi), h = MulDiv(r.bottom, 96, dpi);
  if (w <= 1 || h <= 1)
    return;
  auto place = [&](int id, int x, int y, int width, int height, bool show = true) {
    auto c = control(id);
    if (!show) {
      ShowWindow(c, SW_HIDE);
      return;
    }
    SetWindowPos(c, nullptr, dip(x), dip(y), std::max(1, dip(width)), std::max(1, dip(height)),
                 SWP_NOZORDER | SWP_NOACTIVATE | SWP_SHOWWINDOW);
  };
  bool paired = desk->partner(this) != nullptr;
  bool scoped = paired && finding;
  int sw = sideWidth = scoped
                           ? std::min(std::max(256, desk->prefs.size * 19), std::max(180, w - 110))
                       : (sidebar || finding) ? std::min(256, std::max(170, w / 3))
                                              : 0;
  int bar = 48, buttons = w - 322;
  place(ToggleSide, 8, 7, 34, 34);
  place(Caption, 51, 7, buttons - 57, 34, buttons > 90);
  place(Pair, buttons, 7, 36, 34, !paired && buttons > 45);
  place(ClosePane, buttons, 7, 36, 34, paired && buttons > 45);
  place(Previous, w - 280, 7, 32, 34);
  // A borderless single-line edit uses the top of its client area as the
  // text origin. Match the adjacent SS_CENTERIMAGE label's line box.
  HDC dc = GetDC(edit);
  auto oldFont = SelectObject(dc, desk->font);
  TEXTMETRICW tm{};
  GetTextMetricsW(dc, &tm);
  SelectObject(dc, oldFont);
  ReleaseDC(edit, dc);
  SetWindowPos(edit, nullptr, dip(w - 247), dip(7) + (dip(34) - tm.tmHeight) / 2, dip(45),
               tm.tmHeight, SWP_NOZORDER | SWP_NOACTIVATE | SWP_SHOWWINDOW);
  place(Total, w - 201, 7, 54, 34);
  place(Next, w - 147, 7, 32, 34);
  place(Find, w - 112, 7, 34, 34);
  place(AddBookmark, w - 77, 7, 34, 34);
  place(Save, w - 42, 7, 34, 34);
  place(Contents, 10, bar + 12, sw / 2 - 10, 29, sidebar && !finding);
  place(Marks, sw / 2, bar + 12, sw / 2 - 10, 29, sidebar && !finding);
  place(Tree, 6, bar + 51, sw - 11, h - bar - 56, sidebar && !finding);
  place(Query, 9, bar + 11, sw - 50, 27, finding);
  place(FinishSearch, sw - 38, bar + 8, 32, 32, finding);
  int segment = (sw - 18) * 3 / 8;
  place(ScopeThis, 9, bar + 44, segment, 29, scoped);
  place(ScopeOther, 9 + segment, bar + 44, segment, 29, scoped);
  place(ScopeBoth, 9 + 2 * segment, bar + 44, sw - 18 - 2 * segment, 29, scoped);
  int row = bar + (scoped ? 79 : 44);
  place(MatchCase, 10, row, sw - 18, 27, finding);
  place(FindPrev, sw - 68, row + 28, 28, 28, finding);
  place(FindNext, sw - 38, row + 28, 28, 28, finding);
  place(FindStatus, 10, row + 29, sw - 85, 26, finding);
  place(Results, 6, row + 61, sw - 12, h - row - 66, finding);
  constexpr int openWidth = 200, openHeight = 60;
  place(OpenCenter, sw + (w - sw - openWidth) / 2, bar + (h - bar - openHeight) / 2,
        openWidth, openHeight, !pages && !loading);
  if (IsWindowVisible(control(Status)))
    place(Status, sw, bar, w - sw, 32);
  int l = sw + 13, y = h - 56;
  bool show = pages && w - sw >= 164;
  place(Smaller, l, y, 32, 34, show);
  place(ZoomValue, l + 32, y, 54, 34, show);
  place(Larger, l + 86, y, 32, 34, show);
  place(FitValue, l + 118, y, 112, 34, show && w - sw > 261);
  place(Flow, l + 230, y, 112, 34, show && w - sw > 366);
  place(Facing, l + 342, y, 34, 34, show && w - sw > 403);
  updateLinkButton();
  SetWindowPos(pane, HWND_BOTTOM, dip(sw), dip(bar), std::max(1, int(r.right) - dip(sw)),
               std::max(1, int(r.bottom) - dip(bar)), SWP_NOACTIVATE | SWP_SHOWWINDOW);
  InvalidateRect(window, nullptr, TRUE);
  if (pages && !loading && visible)
    request();
}
bool Viewer::hasPageLinks() const {
  int i = desk->index(const_cast<Viewer *>(this));
  if (i < 0)
    return false;
  auto here = [&](const Anchor &a) {
    return a.id == desk->workspace.ids[i] && a.passage.page == view.page;
  };
  for (auto &m : desk->workspace.marks)
    if (m.target && (here(m.source) || here(*m.target)))
      return true;
  return false;
}
void Viewer::placeLinkButton() {
  auto handle = control(LinkButton);
  if (!pages || !hasPageLinks()) {
    ShowWindow(handle, SW_HIDE);
    return;
  }
  RECT r{};
  GetClientRect(window, &r);
  int size = dip(48), x = std::max(dip(sideWidth), int(r.right) - size - dip(16));
  int y = std::max(dip(48), int(r.bottom) - size - dip(16));
  x = linkPosition.x < 0 ? x : std::clamp(int(linkPosition.x), dip(sideWidth), x);
  y = linkPosition.x < 0 ? dip(64) : std::clamp(int(linkPosition.y), dip(48), y);
  SetWindowPos(handle, HWND_TOP, x, y, size, size, SWP_SHOWWINDOW | SWP_NOACTIVATE);
}
void Viewer::updateLinkButton() {
  int i = desk->index(this);
  placeLinkButton();
  auto connect = control(ConnectHere);
  if (i >= 0 && desk->linking && desk->linking->id != desk->workspace.ids[i]) {
    RECT r{};
    GetClientRect(window, &r);
    auto label = state.selection.length ? L"Link to Selected Text" : L"Link to This Page";
    if (labelText(connect) != label)
      SetWindowTextW(connect, label);
    int width = std::max(1, std::min(dip(218), int(r.right) - dip(sideWidth + 30)));
    // Stack the target above the last visible zoom control when space is tight.
    int x = int(r.right) - width - dip(20), y = int(r.bottom) - dip(78);
    for (int id : {Facing, Flow, FitValue, Larger}) {
      auto button = control(id);
      if (!(GetWindowLongW(button, GWL_STYLE) & WS_VISIBLE))
        continue;
      RECT zoom{};
      GetWindowRect(button, &zoom);
      MapWindowPoints(nullptr, window, reinterpret_cast<POINT *>(&zoom), 2);
      if (x < zoom.right + dip(10))
        y = zoom.top - dip(66);
      break;
    }
    SetWindowPos(connect, HWND_TOP, x, y, width, dip(56), SWP_SHOWWINDOW | SWP_NOACTIVATE);
  } else
    ShowWindow(connect, SW_HIDE);
  showActions();
}
void Viewer::clearPassage() {
  state.selection = {};
  markIndex = -1;
  expandedActions = false;
  engine.enqueue([this](Session &s) {
    s.resetSelection();
    engine.publish(s);
  });
  showActions();
}
void Viewer::pageText() {
  SetWindowTextW(edit, pages ? std::to_wstring(view.page + 1).c_str() : L"");
}
void Viewer::updateButtons() {
  bool ok = pages && !loading;
  EnableWindow(edit, ok);
  EnableWindow(control(Previous), ok && view.page >= (view.facing ? 2 : 1));
  EnableWindow(control(Next),
               ok && (view.facing ? (view.page / 2 + 1) * 2 : view.page + 1) < pages);
  for (int id : {Find, Save, AddBookmark})
    EnableWindow(control(id), ok);
  auto set = [&](int id, wstring s) {
    if (labelText(control(id)) != s)
      SetDlgItemTextW(window, id, s.c_str());
  };
  set(Total, pages ? L"of " + std::to_wstring(pages) : L"");
  set(Caption, path.empty() ? product : localName(path) + (state.dirty ? L" *" : L""));
  set(Flow, view.continuous ? L"Continuous" : L"Single");
  set(FitValue, view.fit == FitMode::Width  ? L"Fit Width"
                : view.fit == FitMode::Page ? L"Fit Page"
                : view.zoom == 1            ? L"Actual Size"
                                            : L"Custom");
  if (image)
    set(ZoomValue, std::to_wstring(int(std::round(image->scale / view.dpiScale * 100))) + L"%");
  InvalidateRect(control(Facing), nullptr, FALSE);
  updateLinkButton();
}
void Viewer::status(const wchar_t *s) {
  auto h = control(Status);
  if (!*s) {
    ShowWindow(h, SW_HIDE);
    return;
  }
  RECT r{};
  GetClientRect(window, &r);
  SetWindowTextW(h, s);
  SetWindowPos(h, HWND_TOP, dip(sideWidth), dip(48), r.right - dip(sideWidth), dip(34),
               SWP_SHOWWINDOW | SWP_NOACTIVATE);
}
void Viewer::choose() {
  if (!loading && !closing)
    desk->open(dialogFile(frame()));
}
void Viewer::openFile(wstring p) {
  if (loading || closing || checkingClose || p.empty())
    return;
  opening = std::move(p);
  loading = true;
  ++view.serial;
  if (visible && desk->active == this)
    SetFocus(window);
  updateButtons();
  ShowWindow(control(OpenCenter), SW_HIDE);
  status(L"Opening PDF\u2026");
  engine.open(opening);
}
void Viewer::opened(OpenResult result) {
  loading = false;
  auto saved = std::exchange(reopening, std::nullopt);
  if (result.pages > 0) {
    path = opening;
    pages = result.pages;
    outline = std::move(result.outline);
    auto serial = view.serial;
    view = {};
    view.serial = serial;
    view.fit = desk->prefs.fit;
    resumeOffset.reset();
    restore.reset();
    int i = desk->index(this);
    if (saved) {
      view = saved->view;
      view.serial = serial;
      view.page = std::min(view.page, pages - 1);
      sidebar = saved->sidebar;
      resumeOffset = saved->offset;
    } else if (i >= 0 && desk->restoring) {
      auto &ws = desk->workspace;
      view = ws.views[i];
      view.serial = serial;
      view.page = std::min(view.page, pages - 1);
      restore = {{ws.x[i], ws.y[i]}};
    }
    destination.reset();
    state.selection = {};
    resetScroll = true;
    back.clear();
    forward.clear();
    hits.clear();
    annotation = -1;
    bookMode = false;
    image.reset();
    discardTarget();
    status(L"");
    branches.clear();
    if (sidebar)
      fillTree();
    if (!saved) {
      std::erase_if(desk->recent, [&](auto &s) { return !_wcsicmp(path.c_str(), s.c_str()); });
      desk->recent.insert(desk->recent.begin(), path);
      if (desk->recent.size() > 10)
        desk->recent.pop_back();
      desk->store();
    }
    desk->refresh();
    if (i >= 0 && desk->pair[1 - i]->pages) {
      desk->restoring = false;
      desk->saveWorkspace();
    }
  } else
    status(result.error == 4 ? L"Password-protected PDF. Choose another file with Ctrl+O."
                             : L"Could not open this PDF. Choose another file with Ctrl+O.");
  pageText();
  updateButtons();
  layout();
}
std::optional<std::pair<double, double>> Viewer::readingOffset() const {
  if (!image || image->page != view.page || painted != view.serial)
    return resumeOffset;
  // Measure sideways panning from the spread center. A maximized window
  // can have wide margins that would shift an entire facing page offscreen
  // when the same document reopens in a smaller window.
  return std::pair{double(offsetX) / image->span, -double(surface.top) / image->displayHeight};
}
void Viewer::activate(bool show) {
  if (visible == show)
    return;
  visible = show;
  ShowWindow(window, show ? SW_SHOWNA : SW_HIDE);
  if (!show) {
    if (desk->partner(this))
      desk->position();
    resumeOffset = readingOffset();
    auto panel = findPanel();
    if (panel->finding && panel->pendingScans && (panel == this || panel->scope)) {
      panel->resetSearch();
      panel->pausedSearch = true;
      panel->updateSearch();
    } else
      ++engine.searchToken;
    request();
    if (closing) {
      image.reset();
      discardTarget();
    }
  } else {
    layout();
    auto panel = findPanel();
    if (panel->finding && panel->visible && (panel == this || panel->pausedSearch) &&
        !(desk->collapsed && panel->scope))
      panel->scan();
  }
}
void Viewer::request() {
  if (!pages || loading || closing)
    return;
  RECT r{};
  GetClientRect(pane, &r);
  view.dpiScale = dpi / 96.;
  view.width = std::max(1, int(r.right) - dip(48));
  view.height = std::max(1, int(r.bottom) - dip(48));
  view.suspended = !visible || IsIconic(frame()) || !r.right || !r.bottom;
  view.paired = desk->partner(this) != nullptr;
  ++view.serial;
  if (scheduled)
    ++coalesced;
  else
    scheduled = PostMessageW(window, submitView, 0, 0) != FALSE;
  if (view.suspended) {
    image.reset();
    discardTarget();
  }
}
void Viewer::receive(Frame f) {
  if (f.serial != view.serial || closing || view.suspended)
    return;
  bitmap.Reset();
  previews.clear();
  if (f.pixels.empty()) {
    image.reset();
    status(L"This page could not be rendered.");
  } else {
    image = std::move(f);
    auto &t = *image;
    RECT r{};
    GetClientRect(pane, &r);
    if (resetScroll) {
      offsetX = 0;
      offsetY = std::max(0, (t.row - int(r.bottom)) / 2 + dip(24));
      resetScroll = false;
    }
    if (anchorZoom) {
      offsetX = int(anchorPoint.x - t.x - anchorX * t.displayWidth - (r.right - t.span) / 2);
      offsetY = int(anchorPoint.y - anchorY * t.displayHeight - (r.bottom - t.row) / 2);
      anchorZoom = false;
    }
    if (resumeOffset) {
      offsetX = int(std::round(resumeOffset->first * t.span));
      offsetY = int(std::round(-resumeOffset->second * t.displayHeight - (r.bottom - t.row) / 2));
      resumeOffset.reset();
    }
    if (restore) {
      offsetX = int(-restore->first * t.displayWidth - t.x - (r.right - t.span) / 2);
      offsetY = int(-restore->second * t.displayHeight - (r.bottom - t.row) / 2);
      restore.reset();
    }
    if (destination && destination->page == t.page && !destination->rects.empty()) {
      auto p = *destination;
      reveal(p);
    }
    updateButtons();
  }
  InvalidateRect(pane, nullptr, FALSE);
}
void Viewer::navigate(int page, bool record) {
  if (page < 0 || page >= pages || loading || page == view.page)
    return;
  if (record) {
    remember(back, view.page);
    forward.clear();
  }
  view.page = page;
  resumeOffset.reset();
  markIndex = -1;
  expandedActions = false;
  annotation = -1;
  state.selection = {};
  state.flags = 0;
  resetScroll = true;
  anchorZoom = false;
  status(L"");
  pageText();
  updateButtons();
  request();
}
void Viewer::zoom(int id, POINT *point) {
  if (!pages)
    return;
  if (point && image) {
    anchorPoint = *point;
    anchorZoom = true;
    anchorX = double(point->x - surface.left - image->x) / image->displayWidth;
    anchorY = double(point->y - surface.top) / image->displayHeight;
  }
  if (id == Fit || id == Width || id == Actual) {
    view.fit = id == Fit ? FitMode::Page : id == Width ? FitMode::Width : FitMode::Manual;
    view.zoom = 1;
    resetScroll = true;
  } else {
    if (view.fit != FitMode::Manual) {
      view.zoom = image ? image->scale / view.dpiScale : 1;
      view.fit = FitMode::Manual;
    }
    view.zoom = std::clamp(view.zoom * (id == Larger ? 1.25 : 0.8), 0.1, 5.);
  }
  updateButtons();
  request();
}
void Viewer::scroll(int x, int y) {
  if (!image)
    return;
  auto &t = *image;
  if (x || y)
    destination.reset();
  offsetX += x;
  offsetY += y;
  if (view.continuous && view.page == t.page) {
    int delta = view.facing ? 2 : 1, first = view.page / delta * delta;
    int nextH = 0, prevH = 0;
    for (auto &p : t.adjacent) {
      if (p.page / delta == first / delta + 1)
        nextH = std::max(nextH, p.displayHeight);
      if (p.page / delta == first / delta - 1)
        prevH = std::max(prevH, p.displayHeight);
    }
    if (nextH && offsetY < -(t.row + t.gap) / 2) {
      offsetY += (t.row + nextH) / 2 + t.gap;
      navigate(first + delta, false);
      resetScroll = false;
    } else if (prevH && offsetY > (t.row + t.gap) / 2) {
      offsetY -= (t.row + prevH) / 2 + t.gap;
      navigate(first - delta, false);
      resetScroll = false;
    }
  }
  InvalidateRect(pane, nullptr, FALSE);
}
void Viewer::scrollBar(int id, int code) {
  if (!image)
    return;
  SCROLLINFO info{sizeof(info), SIF_ALL};
  if (!GetScrollInfo(control(id), SB_CTL, &info))
    return;
  int pos = info.nPos, maximum = info.nMax - int(info.nPage) + 1;
  switch (code) {
  case SB_TOP:
    pos = 0;
    break;
  case SB_BOTTOM:
    pos = maximum;
    break;
  case SB_LINEUP:
    pos -= dip(32);
    break;
  case SB_LINEDOWN:
    pos += dip(32);
    break;
  case SB_PAGEUP:
    pos -= int(info.nPage);
    break;
  case SB_PAGEDOWN:
    pos += int(info.nPage);
    break;
  case SB_THUMBTRACK:
  case SB_THUMBPOSITION:
    pos = info.nTrackPos;
    break;
  default:
    return;
  }
  pos = std::clamp(pos, 0, maximum);
  if (id == Horizontal) {
    scroll(info.nPos - pos, 0);
    return;
  }
  if (view.continuous && maximum > 0) {
    int n = view.facing ? 2 : 1, rows = (pages + n - 1) / n;
    int step = image->row + image->gap, dy = std::max(0, (image->row - view.height + 1) / 2);
    double at = double(pos) / maximum * ((rows - 1.) * step + 2 * dy) - dy;
    int row = std::clamp(int(std::round(at / step)), 0, rows - 1);
    if (view.page / n != row)
      navigate(row * n);
    offsetY = int(double(row) * step - at);
    resetScroll = false;
    InvalidateRect(pane, nullptr, FALSE);
  } else
    scroll(0, info.nPos - pos);
}
void Viewer::wheel(int delta, bool ctrl, POINT point, bool horizontal) {
  if (!image)
    return;
  if (ctrl) {
    ScreenToClient(pane, &point);
    zoom(delta > 0 ? Larger : Smaller, &point);
    return;
  }
  int amount = MulDiv(delta, dip(94), 120);
  if (horizontal)
    scroll(-amount, 0);
  else if (!view.continuous && image->row <= view.height)
    command(delta > 0 ? Previous : Next);
  else if (!view.continuous && image->page == view.page) {
    int maximum = std::max(0, (image->row - view.height + 1) / 2);
    if (amount < 0 && offsetY <= -maximum)
      command(Next);
    else if (amount > 0 && offsetY >= maximum) {
      int old = view.page;
      command(Previous);
      if (old != view.page) {
        resetScroll = false;
        offsetY = -1000000;
      }
    } else
      scroll(0, amount);
  } else
    scroll(0, amount);
}

void Viewer::command(int id) {
  if (id == Open || id == OpenCenter) {
    choose();
    return;
  }
  if (id == LinkButton) {
    pageLinks();
    return;
  }
  if (id == ConnectHere) {
    desk->tandem(LinkFinish);
    return;
  }
  if (id == SelectionLink) {
    desk->tandem(LinkStart);
    return;
  }
  if (id == MoreActions) {
    expandedActions = true;
    showActions();
    return;
  }
  if (id == SelectionCopy || id == SelectionFind) {
    if (id == SelectionCopy)
      action(Copy);
    else
      desk->tandem(OtherFind);
    clearPassage();
    return;
  }
  if (id == JumpLink || id == RemoveLink) {
    int k = markIndex;
    if (k < 0 || k >= int(desk->workspace.marks.size()) || !desk->workspace.marks[k].target)
      return;
    if (id == JumpLink) {
      markIndex = -1;
      showActions();
      desk->tandem(LinkBase + k);
    } else
      desk->tandem(DeleteLink);
    return;
  }
  if (id == Status) {
    status(L"");
    return;
  }
  if (id == ToggleSide || id == Contents || id == Marks) {
    if (finding)
      find(false);
    else if (id == ToggleSide) {
      sidebar = !sidebar;
      if (sidebar && branches.empty())
        fillTree();
    } else {
      sidebar = true;
      bookMode = id == Marks;
      fillTree();
    }
    layout();
    return;
  }
  if (!pages || loading || closing)
    return;
  if (id == Find) {
    find(true);
    return;
  }
  if (id == FinishSearch) {
    find(false);
    return;
  }
  if (id == FindNext || id == FindPrev) {
    auto panel = findPanel();
    panel->match(panel->hitIndex + (id == FindNext ? 1 : -1));
    return;
  }
  if (id >= ScopeThis && id <= ScopeBoth) {
    scope = id - ScopeThis;
    scan();
    SetFocus(search);
    return;
  }
  if (id == MatchCase) {
    scan();
    return;
  }
  if (id == Save) {
    save();
    return;
  }
  if (id == GoPage) {
    SetFocus(edit);
    SendMessageW(edit, EM_SETSEL, 0, -1);
    return;
  }
  if (id == AddBookmark || id == RenameMark || id == DeleteMark) {
    bookmark(id);
    return;
  }
  if (id == FitValue || id == Flow || id == ZoomValue) {
    auto m = CreatePopupMenu();
    RECT r{};
    GetWindowRect(control(id), &r);
    if (id == Flow) {
      item(m, Single, L"Single", true, !view.continuous);
      item(m, Continuous, L"Continuous", true, view.continuous);
    } else if (id == FitValue) {
      item(m, Width, L"Fit Width");
      item(m, Fit, L"Fit Page");
      item(m, Actual, L"Actual Size");
    } else
      for (int p : {25, 50, 75, 100, 125, 150, 200, 300, 400, 500})
        item(m, 14000 + p, (std::to_wstring(p) + L"%").c_str());
    desk->styleMenu(window, m);
    int choice =
        TrackPopupMenu(m, TPM_RETURNCMD | TPM_BOTTOMALIGN, r.left, r.top, 0, window, nullptr);
    DestroyMenu(m);
    if (choice > 14000) {
      view.fit = FitMode::Manual;
      view.zoom = (choice - 14000) / 100.;
      request();
    } else if (choice)
      command(choice);
    return;
  }
  if ((id >= Undo && id <= Browser) || (id >= Highlight && id <= DeleteNote)) {
    action(id);
    return;
  }
  SetFocus(window);
  status(L"");
  if (id == Previous || id == Next) {
    int n = view.facing ? 2 : 1;
    navigate((view.page / n + (id == Next ? 1 : -1)) * n);
  }
  if (id == FirstPage || id == LastPage)
    navigate(id == FirstPage ? 0 : pages - 1);
  if (id == Back || id == Forward) {
    auto &src = id == Back ? back : forward;
    if (src.empty())
      return;
    remember(id == Back ? forward : back, view.page);
    int p = src.back();
    src.pop_back();
    navigate(p, false);
  }
  if (id == Larger || id == Smaller || id == Fit || id == Width || id == Actual)
    zoom(id);
  if (id == Single || id == Continuous || id == Facing || (id >= RotLeft && id <= ResetRot)) {
    if (id == Facing)
      view.facing = !view.facing;
    else if (id == Single || id == Continuous)
      view.continuous = id == Continuous;
    else
      view.rotation = id == ResetRot ? 0 : (view.rotation + (id == RotRight ? 1 : 3)) % 4;
    resetScroll = true;
    updateButtons();
    request();
  }
}

bool Viewer::key(HWND source, UINT vk, bool ctrl, bool alt, bool shift) {
  if (ctrl && vk == 'O') {
    choose();
    return true;
  }
  if (ctrl && !alt && !shift && vk == 'T') {
    desk->command(NewTab);
    return true;
  }
  if (ctrl && !alt && !shift && vk == 'W') {
    desk->command(ClosePDF);
    return true;
  }
  if (ctrl && vk == VK_TAB) {
    desk->command(shift ? PrevTab : NextTab);
    return true;
  }
  if (ctrl && vk == VK_OEM_COMMA) {
    desk->settings();
    return true;
  }
  if (vk == VK_F11) {
    desk->command(FullScreen);
    return true;
  }
  if (vk == VK_ESCAPE && finding) {
    find(false);
    return true;
  }
  if (vk == VK_ESCAPE && desk->linking) {
    desk->command(CancelLink);
    return true;
  }
  if (ctrl && vk == 'F') {
    command(Find);
    return true;
  }
  if (ctrl && vk == 'S') {
    command(shift ? ToggleSide : Save);
    return true;
  }
  if (ctrl && vk == 'J') {
    desk->command(SwitchPane);
    return true;
  }
  if (ctrl && (vk == 'G' || vk == 'L') && !shift) {
    command(GoPage);
    return true;
  }
  if (vk == VK_F3) {
    command(shift ? FindPrev : FindNext);
    return true;
  }
  if (editControl(source)) {
    if (ctrl && vk == 'A') {
      SendMessageW(source, EM_SETSEL, 0, -1);
      return true;
    }
    if (vk != VK_RETURN && vk != VK_ESCAPE)
      return false;
    if (source == search) {
      command(vk == VK_ESCAPE ? FinishSearch : shift ? FindPrev : FindNext);
      return true;
    }
    BOOL valid = FALSE;
    UINT n = GetDlgItemInt(window, Page, &valid, FALSE);
    SetFocus(window);
    if (vk == VK_RETURN && valid && n && n <= UINT(pages))
      navigate(int(n) - 1);
    pageText();
    return true;
  }
  if (source == tree || source == list) {
    if (source == tree && bookMode && (vk == VK_F2 || vk == VK_DELETE)) {
      bookmark(vk == VK_F2 ? RenameMark : DeleteMark);
      return true;
    }
    if (!ctrl && !alt && vk != VK_ESCAPE)
      return false;
  }
  if (!pages || loading)
    return false;
  if (ctrl && alt && vk == VK_OEM_4) {
    desk->command(LinkBack);
    return true;
  }
  if (ctrl) {
    int cmd = 0;
    switch (vk) {

    case 'D':
      cmd = AddBookmark;
      break;
    case 'E':
      cmd = SearchSelection;
      break;
    case 'C':
      cmd = Copy;
      break;
    case 'X':
      cmd = Cut;
      break;
    case 'V':
      cmd = Paste;
      break;
    case 'A':
      cmd = shift ? Deselect : SelectAll;
      break;
    case 'Y':
      cmd = Redo;
      break;
    case 'Z':
      cmd = shift ? Redo : Undo;
      break;
    case 'H':
      if (shift)
        cmd = Highlight;
      break;
    case 'N':
      if (shift)
        cmd = Note;
      break;
    case 'R':
      if (shift)
        cmd = RotRight;
      break;
    case 'L':
      if (shift)
        cmd = RotLeft;
      break;
    case '0':
      cmd = Fit;
      break;
    case VK_OEM_4:
      cmd = Back;
      break;
    case VK_OEM_6:
      cmd = Forward;
      break;
    case VK_OEM_PLUS:
    case VK_ADD:
      cmd = Larger;
      break;
    case VK_OEM_MINUS:
    case VK_SUBTRACT:
      cmd = Smaller;
      break;
    }
    if (cmd) {
      desk->command(cmd);
      return true;
    }
  }
  if (vk == VK_ESCAPE) {
    if (finding)
      find(false);
    else if (desk->fullscreen)
      desk->command(FullScreen);
    else
      command(Deselect);
    return true;
  }
  if ((state.flags & 1) || waitingFocus) {
    if (vk == VK_TAB || vk == VK_LEFT || vk == VK_RIGHT || vk == VK_UP || vk == VK_DOWN ||
        vk == VK_DELETE || vk == VK_HOME || vk == VK_END) {
      input(3, vk, (shift ? 1 : 0) | (ctrl ? 2 : 0));
      input(4, vk, 0);
      return true;
    }
    return false;
  }
  if (alt && (vk == VK_LEFT || vk == VK_RIGHT))
    command(vk == VK_LEFT ? Back : Forward);
  else if (ctrl || alt)
    return false;
  else if (vk == VK_SPACE && source == window)
    command(shift ? Previous : Next);
  else if (vk == VK_RIGHT || vk == VK_DOWN || vk == VK_NEXT)
    command(Next);
  else if (vk == VK_LEFT || vk == VK_UP || vk == VK_PRIOR)
    command(Previous);
  else if (vk == VK_HOME || vk == VK_END)
    command(vk == VK_HOME ? FirstPage : LastPage);
  else
    return false;
  return true;
}

void Viewer::discardTarget() {
  previews.clear();
  bitmap.Reset();
  target.Reset();
}
void Viewer::paint() {
  ++paints;
  RECT r{};
  GetClientRect(pane, &r);
  if (!factory || !r.right || !r.bottom || !visible || IsIconic(frame()))
    return;
  if (!target) {
    auto props = D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_SOFTWARE);
    props.dpiX = props.dpiY = 96;
    if (FAILED(factory->CreateHwndRenderTarget(
            props,
            D2D1::HwndRenderTargetProperties(pane, D2D1::SizeU(r.right, r.bottom),
                                             D2D1_PRESENT_OPTIONS_IMMEDIATELY),
            &target))) {
      status(L"Could not create a Direct2D surface.");
      return;
    }
  }
  target->BeginDraw();
  target->Clear(D2D1::ColorF(desk->canvas));
  if (image) {
    auto &f = *image;
    int dx = std::max(0, (f.span - view.width + 1) / 2),
        dy = std::max(0, (f.row - view.height + 1) / 2);
    offsetX = std::clamp(offsetX, -dx, dx);
    int n = view.facing ? 2 : 1;
    int extent = (f.row + f.gap) / 2 + 1;
    offsetY =
        std::clamp(offsetY, view.continuous && (view.page / n + 1) * n < pages ? -extent : -dy,
                   view.continuous && view.page >= n ? extent : dy);
    // Child controls overlay the margins, so showing a scrollbar never
    // changes the render viewport or initiates another layout pass.
    auto bar = [&](int id, double distance, double pos, int viewport) {
      auto h = control(id);
      if (distance <= 0) {
        if (IsWindowVisible(h))
          ShowWindow(h, SW_HIDE);
        return;
      }
      double factor = std::min(1., 1000000000. / distance);
      int page = std::max(1, int(viewport * factor)), range = int(distance * factor);
      SCROLLINFO info{sizeof(info), SIF_RANGE | SIF_PAGE | SIF_POS,         0, range + page - 1,
                      UINT(page),   std::clamp(int(pos * factor), 0, range)};
      SetScrollInfo(h, SB_CTL, &info, TRUE);
      int b = dip(14), top = dip(48), left = dip(sideWidth);
      if (id == Vertical)
        SetWindowPos(h, nullptr, left + r.right - b, top, b, std::max(1, int(r.bottom) - b),
                     SWP_NOACTIVATE | SWP_NOZORDER | SWP_SHOWWINDOW);
      else
        SetWindowPos(h, nullptr, left, top + r.bottom - b, std::max(1, int(r.right) - b), b,
                     SWP_NOACTIVATE | SWP_NOZORDER | SWP_SHOWWINDOW);
    };
    double stride = view.continuous ? f.row + f.gap : 0;
    bar(Vertical, 2. * dy + stride * ((pages - 1) / n), dy - offsetY + stride * (view.page / n),
        r.bottom);
    bar(Horizontal, 2. * dx, dx - offsetX, r.right);
    int left = (r.right - f.span) / 2 + offsetX, top = (r.bottom - f.row) / 2 + offsetY;
    surface = {left, top, left + f.span, top + f.row};
    auto draw = [&](Tile &t, ComPtr<ID2D1Bitmap> &b) {
      float x = float(left + t.x), y = float(top + t.y);
      if (x >= r.right || y >= r.bottom || x + t.displayWidth <= 0 || y + t.displayHeight <= 0)
        return;
      if (!b) {
        auto props = D2D1::BitmapProperties(
            D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_IGNORE));
        if (FAILED(target->CreateBitmap(D2D1::SizeU(t.width, t.height), t.pixels.data(), t.stride,
                                        props, &b)))
          return;
      }
      target->DrawBitmap(b.Get(), D2D1::RectF(x, y, x + t.displayWidth, y + t.displayHeight));
      drawOverlays(t, x, y);
    };
    draw(f, bitmap);
    previews.resize(f.adjacent.size());
    for (size_t i = 0; i < f.adjacent.size(); ++i)
      draw(f.adjacent[i], previews[i]);
  }
  if (auto other = desk->partner(this)) {
    bool incoming = desk->linking && desk->linking->id != desk->workspace.ids[desk->index(this)];
    if (incoming || desk->active == this) {
      ComPtr<ID2D1SolidColorBrush> accent;
      if (SUCCEEDED(target->CreateSolidColorBrush(D2D1::ColorF(1.f, .76f, .57f), &accent))) {
        float w = float(dip(incoming ? 5 : 3)), half = w / 2;
        target->DrawRectangle(D2D1::RectF(half, half, r.right - half, r.bottom - half),
                              accent.Get(), w);
      }
    }
  }
  HRESULT hr = target->EndDraw();
  if (desk->partner(this))
    showActions();
  if (FAILED(hr)) {
    discardTarget();
    if (hr == D2DERR_RECREATE_TARGET)
      InvalidateRect(pane, nullptr, FALSE);
    else
      status(L"Direct2D could not display the page.");
  } else if (image && bitmap && painted != image->serial) {
    painted = image->serial;
    paintedAt = std::chrono::steady_clock::now();
  }
}
LRESULT CALLBACK Viewer::paneProc(HWND h, UINT m, WPARAM w, LPARAM l) {
  if (m == WM_NCCREATE)
    SetWindowLongPtrW(h, GWLP_USERDATA,
                      LONG_PTR(reinterpret_cast<CREATESTRUCTW *>(l)->lpCreateParams));
  if (!GetWindowLongPtrW(h, GWLP_USERDATA))
    return DefWindowProcW(h, m, w, l);
  auto &v = from(h);
  POINT p{GET_X_LPARAM(l), GET_Y_LPARAM(l)};
  switch (m) {
  case WM_SIZE:
    if (v.target && FAILED(v.target->Resize(D2D1::SizeU(LOWORD(l), HIWORD(l)))))
      v.discardTarget();
    InvalidateRect(h, nullptr, FALSE);
    return 0;
  case WM_PAINT: {
    PAINTSTRUCT ps{};
    BeginPaint(h, &ps);
    v.paint();
    EndPaint(h, &ps);
    return 0;
  }
  case WM_LBUTTONDOWN:
  case WM_LBUTTONDBLCLK:
  case WM_MBUTTONDOWN:
    v.desk->activate(&v);
    SetFocus(v.window);
    if (!v.pages || v.loading)
      return 0;
    v.markIndex = -1;
    v.expandedActions = false;
    v.dragging = m == WM_MBUTTONDOWN || GetKeyState(VK_MENU) < 0;
    v.last = p;
    SetCapture(h);
    if (!v.dragging) {
      v.selecting = true;
      v.pointer(m == WM_LBUTTONDBLCLK ? 6 : 1, p, int(w));
    }
    return 0;
  case WM_MOUSEMOVE:
    if (v.dragging) {
      v.scroll(p.x - v.last.x, p.y - v.last.y);
      v.last = p;
    } else if (v.selecting)
      v.pointer(0, p, int(w));
    return 0;
  case WM_LBUTTONUP:
  case WM_MBUTTONUP:
    if (v.selecting)
      v.pointer(2, p, int(w));
    if (GetCapture() == h)
      ReleaseCapture();
    return 0;
  case WM_CAPTURECHANGED:
    v.dragging = v.selecting = false;
    v.showActions();
    return 0;
  case WM_GESTURE: {
    GESTUREINFO info{sizeof(info)};
    if (!GetGestureInfo(HGESTUREINFO(l), &info) || info.dwID != GID_ZOOM)
      break;
    double distance = double(DWORD(info.ullArguments));
    if (!(info.dwFlags & GF_BEGIN) && v.pinchDistance > 0 && distance > 0 && v.image) {
      POINT at{info.ptsLocation.x, info.ptsLocation.y};
      ScreenToClient(h, &at);
      double current =
          v.view.fit == FitMode::Manual ? v.view.zoom : v.image->scale / v.view.dpiScale;
      v.zoom(Larger, &at);
      v.view.zoom = std::clamp(current * distance / v.pinchDistance, .1, 5.);
    }
    v.pinchDistance = distance;
    CloseGestureInfoHandle(HGESTUREINFO(l));
    return 0;
  }
  case WM_CONTEXTMENU:
    v.desk->activate(&v);
    v.context(p);
    return 0;
  case WM_MOUSEWHEEL:
  case WM_MOUSEHWHEEL:
    v.wheel(GET_WHEEL_DELTA_WPARAM(w), w & MK_CONTROL, p, m == WM_MOUSEHWHEEL || (w & MK_SHIFT));
    return 0;
  }
  return DefWindowProcW(h, m, w, l);
}

LRESULT CALLBACK Viewer::windowProc(HWND h, UINT m, WPARAM w, LPARAM l) {
  if (m == WM_NCCREATE) {
    auto v = static_cast<Viewer *>(reinterpret_cast<CREATESTRUCTW *>(l)->lpCreateParams);
    v->window = h;
    SetWindowLongPtrW(h, GWLP_USERDATA, LONG_PTR(v));
  }
  if (!GetWindowLongPtrW(h, GWLP_USERDATA))
    return DefWindowProcW(h, m, w, l);
  auto &v = from(h);
  auto &a = *v.desk;
  switch (m) {
  case WM_MENUSELECT: {
    int id = LOWORD(w);
    v.hotMark =
        id >= LinkBase && id < LinkBase + int(a.workspace.marks.size()) ? id - LinkBase : -1;
    InvalidateRect(v.pane, nullptr, FALSE);
    return 0;
  }
  case WM_HSCROLL:
  case WM_VSCROLL:
    if (l)
      v.scrollBar(GetDlgCtrlID(HWND(l)), LOWORD(w));
    return 0;
  case WM_CREATE:
    v.createControls();
    return 0;
  case WM_SIZE:
    v.layout();
    return 0;
  case WM_ERASEBKGND: {
    RECT r{};
    GetClientRect(h, &r);
    FillRect(HDC(w), &r, a.background);
    r.right = v.dip(v.sideWidth);
    r.top = v.dip(48);
    FillRect(HDC(w), &r, a.panel);
    return 1;
  }
  case WM_MEASUREITEM:
    if (reinterpret_cast<MEASUREITEMSTRUCT *>(l)->CtlType == ODT_MENU) {
      return SendMessageW(v.frame(), m, w, l);
    }
    break;
  case WM_DRAWITEM:
    if (reinterpret_cast<DRAWITEMSTRUCT *>(l)->CtlType == ODT_MENU)
      return SendMessageW(v.frame(), m, w, l);
    if (w == Results) {
      v.drawResult(*reinterpret_cast<DRAWITEMSTRUCT *>(l));
      return TRUE;
    }
    drawButton(v, *reinterpret_cast<DRAWITEMSTRUCT *>(l));
    return TRUE;
  case WM_CTLCOLORSTATIC:
  case WM_CTLCOLOREDIT:
  case WM_CTLCOLORLISTBOX: {
    int id = GetDlgCtrlID(HWND(l));
    bool side = id == Results || id == FindStatus || id == MatchCase;
    SetTextColor(HDC(w), a.fg);
    SetBkColor(HDC(w), side ? a.side : a.bg);
    return LRESULT(side ? a.panel : a.background);
  }
  case WM_COMMAND: {
    int id = LOWORD(w), code = HIWORD(w);
    if (id == Page && code == EN_KILLFOCUS)
      v.pageText();
    else if (id == Query && code == EN_CHANGE && v.finding) {
      v.resetSearch();
      if (!labelText(v.search).empty()) {
        SetDlgItemTextW(h, FindStatus, L"Searching\u2026");
        SetTimer(h, 2, 250, nullptr);
      }
    } else if (id == Results && code == LBN_SELCHANGE)
      v.match(int(SendMessageW(v.list, LB_GETCURSEL, 0, 0)));
    else if (code == BN_CLICKED && id != Page && id != Query && id != Results) {
      a.activate(&v, false);
      a.command(id);
    }
    return 0;
  }
  case WM_TIMER:
    if (w == 2) {
      KillTimer(h, 2);
      if (v.finding)
        v.scan();
    }
    return 0;
  case WM_NOTIFY: {
    auto p = reinterpret_cast<NMTREEVIEWW *>(l);
    if (p->hdr.hwndFrom == v.tree && p->hdr.code == TVN_ITEMEXPANDINGW && p->action == TVE_EXPAND &&
        !TreeView_GetChild(v.tree, p->itemNew.hItem)) {
      v.expandBranch(p->itemNew.hItem, int(p->itemNew.lParam) + 1);
      return FALSE;
    }
    if (p->hdr.hwndFrom == v.tree && p->hdr.code == TVN_SELCHANGEDW && p->action != TVC_UNKNOWN) {
      int i = int(p->itemNew.lParam);
      auto &data = v.bookMode ? a.bookmarks[v.path] : v.outline;
      if (i >= 0 && i < int(data.size()))
        v.navigate(data[i].page);
    }
    break;
  }
  case WM_CHAR:
    if (w >= 32 || w == 8 || w == 13)
      v.input(5, int(w), 0);
    return 0;
  case WM_MOUSEWHEEL:
  case WM_MOUSEHWHEEL:
    v.wheel(GET_WHEEL_DELTA_WPARAM(w), w & MK_CONTROL, {GET_X_LPARAM(l), GET_Y_LPARAM(l)},
            m == WM_MOUSEHWHEEL || (w & MK_SHIFT));
    return 0;
  case WM_DROPFILES:
    SendMessageW(v.frame(), m, w, l);
    return 0;
  case submitView:
    v.scheduled = false;
    if (!v.loading && !v.closing)
      v.engine.request(v.view);
    return 0;
  case engineReady:
    if (!v.closing)
      v.engine.receive();
    return 0;
  case engineStopped:
    PostMessageW(a.main, paneClosed, 0, LPARAM(&v));
    return 0;
  case WM_CLOSE:
    // A reader is a child window. Only the top-level frame handles application exit.
    a.close(&v);
    return 0;
  case WM_DESTROY:
    if (v.tips)
      DestroyWindow(v.tips);
    return 0;
  }
  return DefWindowProcW(h, m, w, l);
}
