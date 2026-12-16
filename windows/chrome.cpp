#include "viewer.h"
#include <windowsx.h>
#include <uxtheme.h>

namespace {
int scaled(HWND h, int n) {
  return MulDiv(n, GetDpiForWindow(h), 96);
}
void fill(HDC dc, RECT r, COLORREF color) {
  SetDCBrushColor(dc, color);
  FillRect(dc, &r, (HBRUSH)GetStockObject(DC_BRUSH));
}
wstring caption(HMENU m, int i) {
  wchar_t label[1024]{};
  GetMenuStringW(m, i, label, 1024, MF_BYPOSITION);
  return label;
}
RECT closeBox(HWND h, RECT r) {
  r.left = r.right - scaled(h, 30);
  r.right -= scaled(h, 4);
  return r;
}
int tabAt(HWND h, POINT point, bool closeOnly) {
  TCHITTESTINFO hit{point};
  int index = TabCtrl_HitTest(h, &hit);
  RECT r{};
  if (index < 0 || !TabCtrl_GetItemRect(h, index, &r))
    return -1;
  auto box = closeBox(h, r);
  return !closeOnly || PtInRect(&box, point) ? index : -1;
}
void paintTabs(Desk &a, HWND h, HDC dc) {
  RECT strip{};
  GetClientRect(h, &strip);
  fill(dc, strip, a.dark ? RGB(24, 24, 24) : RGB(228, 232, 236));
  int active = TabCtrl_GetCurSel(h);
  auto font = SelectObject(dc, a.font);
  SetBkMode(dc, TRANSPARENT);
  for (int i = 0; i < TabCtrl_GetItemCount(h); ++i) {
    RECT r{};
    if (!TabCtrl_GetItemRect(h, i, &r) || r.right <= 0 || r.left >= strip.right)
      continue;
    auto x = closeBox(h, r);
    r.top = scaled(h, 3);
    r.bottom = strip.bottom - scaled(h, 2);
    r.left += scaled(h, 2);
    r.right -= scaled(h, 2);
    bool selected = i == active;
    auto bg = selected        ? (a.dark ? RGB(68, 68, 71) : RGB(255, 255, 255))
              : i == a.hotTab ? (a.dark ? RGB(55, 55, 58) : RGB(240, 243, 248))
              : a.dark        ? RGB(38, 38, 40)
                              : RGB(213, 219, 226);
    auto pen = SelectObject(dc, GetStockObject(NULL_PEN));
    auto brush = SelectObject(dc, GetStockObject(DC_BRUSH));
    SetDCBrushColor(dc, bg);
    RoundRect(dc, r.left, r.top, r.right, r.bottom, scaled(h, 9), scaled(h, 9));
    SelectObject(dc, pen);
    SelectObject(dc, brush);
    if (selected) {
      RECT line{r.left + scaled(h, 8), r.bottom - scaled(h, 3), r.right - scaled(h, 8), r.bottom};
      fill(dc, line, a.dark ? RGB(103, 196, 255) : GetSysColor(COLOR_HIGHLIGHT));
    }
    x.top = r.top + scaled(h, 3);
    x.bottom = r.bottom - scaled(h, 3);
    if (i == a.hotClose)
      fill(dc, x, a.dark ? RGB(98, 98, 102) : RGB(194, 202, 212));
    SetTextColor(dc, selected ? a.fg : a.dark ? RGB(207, 207, 212) : RGB(53, 60, 68));
    RECT title{r.left + scaled(h, 11), r.top, x.left - scaled(h, 3), r.bottom};
    wchar_t label[1024]{};
    TCITEMW item{};
    item.mask = TCIF_TEXT;
    item.pszText = label;
    item.cchTextMax = 1024;
    TabCtrl_GetItem(h, i, &item);
    DrawTextW(dc, label, -1, &title, DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS);
    DrawTextW(dc, L"\u00d7", -1, &x, DT_SINGLELINE | DT_VCENTER | DT_CENTER);
    if (selected && GetFocus() == h)
      DrawFocusRect(dc, &title);
  }
  SelectObject(dc, font);
}
LRESULT CALLBACK tabProc(HWND h, UINT msg, WPARAM w, LPARAM l, UINT_PTR, DWORD_PTR data) {
  auto &a = *reinterpret_cast<Desk *>(data);
  POINT p{GET_X_LPARAM(l), GET_Y_LPARAM(l)};
  switch (msg) {
  case WM_ERASEBKGND:
    return 1;
  case WM_PRINTCLIENT:
    paintTabs(a, h, HDC(w));
    return 0;
  case WM_PAINT: {
    PAINTSTRUCT ps{};
    auto dc = BeginPaint(h, &ps);
    paintTabs(a, h, dc);
    EndPaint(h, &ps);
    return 0;
  }
  case WM_MOUSEMOVE:
  case WM_MOUSELEAVE: {
    int hot = msg == WM_MOUSELEAVE ? -1 : tabAt(h, p, false);
    int x = msg == WM_MOUSELEAVE ? -1 : tabAt(h, p, true);
    if (hot != a.hotTab || x != a.hotClose) {
      if (hot >= 0) {
        TRACKMOUSEEVENT t{sizeof(t), TME_LEAVE, h};
        TrackMouseEvent(&t);
      }
      a.hotTab = hot;
      a.hotClose = x;
      InvalidateRect(h, nullptr, FALSE);
    }
    if (a.pressedTab)
      return 0;
    break;
  }
  case WM_LBUTTONDOWN:
  case WM_LBUTTONDBLCLK:
  case WM_MBUTTONDOWN: {
    int i = tabAt(h, p, msg != WM_MBUTTONDOWN);
    if (i >= 0 && i < int(a.docs.size())) {
      a.pressedTab = a.docs[i];
      SetCapture(h);
      return 0;
    }
    break;
  }
  case WM_CAPTURECHANGED:
    a.pressedTab = nullptr;
    break;
  case WM_LBUTTONUP:
  case WM_MBUTTONUP:
    if (a.pressedTab) {
      int i = tabAt(h, p, msg != WM_MBUTTONUP);
      auto doc = a.pressedTab;
      a.pressedTab = nullptr;
      ReleaseCapture();
      if (i >= 0 && i < int(a.docs.size()) && a.docs[i] == doc)
        a.close(doc);
      return 0;
    }
    break;
  }
  return DefSubclassProc(h, msg, w, l);
}
} // namespace
void Desk::setupTabs() {
  SetWindowTheme(tabs, L"", L"");
  SetWindowSubclass(tabs, tabProc, 1, DWORD_PTR(this));
}
void Desk::sizeTabs(int width) {
  int n = std::max(1, int(docs.size()));
  int w = std::clamp((width - scaled(tabs, 8)) / n - scaled(tabs, 5), scaled(tabs, 124),
                     scaled(tabs, 250));
  TabCtrl_SetItemSize(tabs, w, scaled(tabs, 34));
}

// Keep Win32's menu tracking, mnemonics and native commands. Store the
// measured dimensions and position with each item, never a transient string.
void Desk::styleMenu(HWND h, HMENU menu, bool bar) {
  if (!menu)
    return;
  MENUINFO style{sizeof(style), MIM_BACKGROUND};
  style.hbrBack = dark ? background : GetSysColorBrush(bar ? COLOR_MENUBAR : COLOR_MENU);
  SetMenuInfo(menu, &style);
  if (!dark)
    return;
  HDC dc = GetDC(h);
  auto old = SelectObject(dc, font);
  for (int i = 0; i < GetMenuItemCount(menu); ++i) {
    MENUITEMINFOW info{sizeof(info)};
    info.fMask = MIIM_FTYPE | MIIM_DATA;
    if (!GetMenuItemInfoW(menu, i, TRUE, &info) || (info.fType & MFT_SEPARATOR))
      continue;
    auto label = caption(menu, i);
    SIZE size{};
    GetTextExtentPoint32W(dc, label.c_str(), int(label.size()), &size);
    int width = size.cx + scaled(h, bar ? 10 : 48);
    int height = std::max(scaled(h, bar ? 25 : 28), int(size.cy) + scaled(h, 6));
    info.fType |= MFT_OWNERDRAW;
    info.dwItemData = ULONG_PTR(i) | (ULONG_PTR(width) << 16) | (ULONG_PTR(height) << 32) |
                      (ULONG_PTR(bar) << 48);
    SetMenuItemInfoW(menu, i, TRUE, &info);
  }
  SelectObject(dc, old);
  ReleaseDC(h, dc);
}
bool Desk::drawMenu(HWND h, const DRAWITEMSTRUCT &d) {
  if (d.CtlType != ODT_MENU || !d.itemData)
    return false;
  HMENU m = reinterpret_cast<HMENU>(d.hwndItem);
  int i = LOWORD(d.itemData);
  bool bar = d.itemData >> 48;
  auto text = caption(m, i);
  auto dc = d.hDC;
  RECT r = d.rcItem;
  bool hot = d.itemState & (ODS_SELECTED | ODS_HOTLIGHT);
  fill(dc, r, hot ? RGB(66, 66, 68) : bg);
  int saved = SaveDC(dc);
  SelectObject(dc, font);
  SetBkMode(dc, TRANSPARENT);
  SetTextColor(dc, (d.itemState & ODS_DISABLED) ? RGB(150, 150, 150) : fg);
  UINT flags = DT_SINGLELINE | DT_VCENTER | ((d.itemState & ODS_NOACCEL) ? DT_HIDEPREFIX : 0);
  if (!bar) {
    if (d.itemState & ODS_CHECKED) {
      auto tick = r;
      tick.right = tick.left + scaled(h, 26);
      DrawTextW(dc, L"\u2713", 1, &tick, flags | DT_CENTER);
    }
    r.left += scaled(h, 28);
    r.right -= scaled(h, 20);
    auto tab = text.find(L'\t');
    if (tab != wstring::npos) {
      DrawTextW(dc, text.c_str() + tab + 1, -1, &r, flags | DT_RIGHT);
      text.resize(tab);
    }
  }
  DrawTextW(dc, text.c_str(), -1, &r, flags | (bar ? DT_CENTER : DT_LEFT));
  RestoreDC(dc, saved);
  return true;
}
