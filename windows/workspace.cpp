#include "viewer.h"
#include <winrt/Windows.Data.Json.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <shellapi.h>
#include <dwmapi.h>
#include <uxtheme.h>
#include <winhttp.h>
#include <bcrypt.h>
#include <fstream>
#include <cmath>
#include <cwctype>

double appleTime() {
  return std::chrono::duration<double>(std::chrono::system_clock::now().time_since_epoch())
             .count() -
         978307200.;
}
namespace {
using namespace winrt::Windows::Data::Json;
using Object = JsonObject;
using Array = JsonArray;
void require(bool condition) {
  if (!condition)
    throw std::runtime_error("Invalid workspace");
}
bool guid(const wstring &s) {
  if (s.size() != 36)
    return false;
  for (int i = 0; i < 36; ++i)
    if ((i == 8 || i == 13 || i == 18 || i == 23) ? s[i] != L'-' : !iswxdigit(s[i]))
      return false;
  return true;
}
wstring stringOf(const Object &o, const wchar_t *k) {
  return wstring(o.GetNamedString(k));
}
auto str(const wstring &s) {
  return JsonValue::CreateStringValue(s);
}
auto num(double n) {
  return JsonValue::CreateNumberValue(n);
}
int integer(const Object &o, const wchar_t *k, int max = INT_MAX) {
  auto n = o.GetNamedNumber(k);
  require(n >= 0 && n <= max && n == std::floor(n));
  return int(n);
}
wstring fingerprint(fs::path path) {
  std::ifstream in(path, std::ios::binary);
  if (!in)
    return {};
  in.seekg(0, std::ios::end);
  auto size = std::streamoff(in.tellg());
  if (size < 0)
    return {};
  std::string bytes(size_t(std::min<std::streamoff>(size, 131072)), 0);
  in.seekg(0);
  in.read(bytes.data(), std::min<std::streamoff>(size, 65536));
  if (size > 65536) {
    in.seekg(std::max<std::streamoff>(65536, size - 65536));
    in.read(bytes.data() + 65536, bytes.size() - 65536);
  }
  bytes += std::to_string(size);
  UCHAR digest[32]{};
  require(BCryptHash(BCRYPT_SHA256_ALG_HANDLE, nullptr, 0, reinterpret_cast<PUCHAR>(bytes.data()),
                     ULONG(bytes.size()), digest, 32) >= 0);
  wstring hex;
  for (auto c : digest) {
    hex += L"0123456789abcdef"[c >> 4];
    hex += L"0123456789abcdef"[c & 15];
  }
  return hex;
}
Object anchorObject(const Anchor &a) {
  Object o;
  auto &p = a.passage;
  o.Insert(L"document", str(a.id));
  o.Insert(L"page", num(p.page));
  o.Insert(L"start", num(p.start));
  o.Insert(L"length", num(p.length));
  o.Insert(L"quote", str(p.text.substr(0, 2000)));
  o.Insert(L"prefix", str(a.prefix));
  o.Insert(L"suffix", str(a.suffix));
  Array rects;
  for (auto &r : p.rects) {
    Array origin, size, rect;
    origin.Append(num(r.x));
    origin.Append(num(r.y));
    size.Append(num(r.width));
    size.Append(num(r.height));
    rect.Append(origin);
    rect.Append(size);
    rects.Append(rect);
  }
  o.Insert(L"rects", rects);
  return o;
}
Anchor readAnchor(Object o, const Workspace &ws) {
  Anchor a;
  auto &p = a.passage;
  a.id = stringOf(o, L"document");
  require(a.id == ws.ids[0] || a.id == ws.ids[1]);
  p.page = integer(o, L"page");
  p.start = integer(o, L"start");
  p.length = integer(o, L"length", 32768);
  p.text = stringOf(o, L"quote");
  a.prefix = stringOf(o, L"prefix");
  a.suffix = stringOf(o, L"suffix");
  require(p.text.size() <= 2000 && a.prefix.size() <= 200 && a.suffix.size() <= 200);
  auto rects = o.GetNamedArray(L"rects");
  require(rects.Size() <= 512);
  for (auto value : rects) {
    auto xy = value.GetArray().GetArrayAt(0), wh = value.GetArray().GetArrayAt(1);
    BrickRect r{xy.GetNumberAt(0), xy.GetNumberAt(1), wh.GetNumberAt(0), wh.GetNumberAt(1)};
    require(std::abs(r.x) < 1e8 && std::abs(r.y) < 1e8 && r.width >= 0 && r.height >= 0 &&
            r.width < 1e8 && r.height < 1e8);
    p.rects.push_back(r);
  }
  return a;
}
Workspace parse(const fs::path &file) {
  require(fs::is_regular_file(file) && fs::file_size(file) <= 8000000);
  std::ifstream in(file, std::ios::binary);
  std::string bytes(std::istreambuf_iterator<char>(in), {});
  Workspace ws;
  ws.original = wide(bytes);
  auto o = Object::Parse(ws.original);
  require(integer(o, L"version") == 1);
  ws.id = stringOf(o, L"id");
  ws.title = stringOf(o, L"title");
  require(guid(ws.id) && ws.title.size() <= 500);
  ws.detached = stringOf(o, L"layout") == L"windows";
  auto docs = o.GetNamedArray(L"documents"), pos = o.GetNamedArray(L"positions"),
       marks = o.GetNamedArray(L"marks");
  require(docs.Size() == 2 && pos.Size() == 2 && marks.Size() <= 10000);
  for (int i : {0, 1}) {
    auto d = docs.GetObjectAt(i), p = pos.GetObjectAt(i);
    ws.ids[i] = stringOf(d, L"id");
    ws.paths[i] = stringOf(d, L"path");
    ws.fingerprints[i] = stringOf(d, L"fingerprint");
    require(guid(ws.ids[i]) && !ws.paths[i].empty() && ws.paths[i].size() < 4096 &&
            ws.paths[i].find(L'\0') == wstring::npos);
    if (d.HasKey(L"bookmark"))
      require(d.GetNamedString(L"bookmark").size() < 1398104);
    auto &v = ws.views[i];
    v.page = integer(p, L"page");
    v.rotation = integer(p, L"rotation", 3);
    v.zoom = p.GetNamedNumber(L"zoom");
    require(v.zoom >= .1 && v.zoom <= 5.);
    auto mode = p.GetNamedString(L"pageMode", L"single");
    require(mode == L"single" || mode == L"continuous" || mode == L"facing" ||
            mode == L"continuousFacing");
    v.facing = mode == L"facing" || mode == L"continuousFacing";
    v.continuous = mode == L"continuous" || mode == L"continuousFacing";
    auto fit = p.GetNamedString(L"fit");
    v.fit = fit == L"page" ? FitMode::Page : fit == L"width" ? FitMode::Width : FitMode::Manual;
    if (v.fit != FitMode::Manual)
      v.zoom = 1;
    ws.x[i] = p.GetNamedNumber(L"pageOffsetX", p.GetNamedNumber(L"scrollX"));
    ws.y[i] = p.GetNamedNumber(L"pageOffsetY", p.GetNamedNumber(L"scrollY"));
    require(std::abs(ws.x[i]) <= 100 && std::abs(ws.y[i]) <= 100);
  }
  require(_wcsicmp(ws.ids[0].c_str(), ws.ids[1].c_str()) != 0);
  for (auto value : marks) {
    auto obj = value.GetObject();
    Mark mark;
    mark.id = stringOf(obj, L"id");
    // Older v1 manifests include these even for links. Preserve them on export.
    if (obj.HasKey(L"note"))
      mark.note = stringOf(obj, L"note");
    mark.pdf = obj.HasKey(L"pdfAnnotation") && obj.GetNamedBoolean(L"pdfAnnotation");
    mark.created = obj.GetNamedNumber(L"created");
    require(guid(mark.id) && mark.note.size() <= 16000);
    mark.source = readAnchor(obj.GetNamedObject(L"source"), ws);
    if (obj.HasKey(L"target"))
      mark.target = readAnchor(obj.GetNamedObject(L"target"), ws);
    ws.marks.push_back(std::move(mark));
  }
  return ws;
}
void writeWorkspace(const Workspace &ws, fs::path file, bool portable) {
  Object root = ws.original.empty() ? Object() : Object::Parse(ws.original);
  root.Insert(L"version", num(1));
  root.Insert(L"id", str(ws.id));
  root.Insert(L"title", str(ws.title));
  root.Insert(L"modified", num(appleTime()));
  root.Insert(L"layout", str(ws.detached ? L"windows" : L"split"));
  Array docs, pos, marks;
  for (int i : {0, 1}) {
    // Preserve opaque Apple bookmarks and file IDs in reference workspaces.
    auto d = ws.original.empty() || portable ? Object()
                                             : root.GetNamedArray(L"documents").GetObjectAt(i);
    auto &v = ws.views[i];
    auto path = portable ? L"Documents/" + ws.ids[i] + L".pdf" : ws.paths[i];
    auto hash = portable                     ? fingerprint(file.parent_path() / path)
                : ws.fingerprints[i].empty() ? fingerprint(path)
                                             : ws.fingerprints[i];
    d.Insert(L"path", str(path));
    d.Insert(L"id", str(ws.ids[i]));
    d.Insert(L"fingerprint", str(hash));
    docs.Append(d);
    Object p;
    p.Insert(L"page", num(v.page));
    p.Insert(L"rotation", num(v.rotation));
    p.Insert(L"zoom", num(v.zoom));
    p.Insert(L"fit", str(v.fit == FitMode::Page    ? L"page"
                         : v.fit == FitMode::Width ? L"width"
                                                   : L"actual"));
    p.Insert(L"scrollX", num(std::max(0., ws.x[i])));
    p.Insert(L"scrollY", num(std::max(0., ws.y[i])));
    p.Insert(L"pageOffsetX", num(ws.x[i]));
    p.Insert(L"pageOffsetY", num(ws.y[i]));
    p.Insert(L"pageMode", str(v.continuous ? (v.facing ? L"continuousFacing" : L"continuous")
                                           : (v.facing ? L"facing" : L"single")));
    pos.Append(p);
  }
  for (auto &m : ws.marks) {
    Object obj;
    obj.Insert(L"id", str(m.id));
    obj.Insert(L"source", anchorObject(m.source));
    if (m.target)
      obj.Insert(L"target", anchorObject(*m.target));
    obj.Insert(L"note", str(m.note));
    obj.Insert(L"created", num(m.created));
    obj.Insert(L"pdfAnnotation", JsonValue::CreateBooleanValue(m.pdf));
    marks.Append(obj);
  }
  root.Insert(L"documents", docs);
  root.Insert(L"positions", pos);
  root.Insert(L"marks", marks);
  auto data = utf8(root.Stringify());
  require(!data.empty() && data.size() < 8000000);
  auto temp = file.parent_path() / (uuid() + L".tmp");
  std::ofstream out(temp, std::ios::binary);
  out.write(data.data(), data.size());
  out.close();
  if (!out || !MoveFileExW(temp.c_str(), file.c_str(),
                           MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
    DeleteFileW(temp.c_str());
    throw std::runtime_error("Write failed");
  }
}
} // namespace

void Desk::captureSession() {
  exitSession = {};
  if (!prefs.reopen || tests)
    return;
  if (pair[0] && pair[1] && pair[0]->pages && pair[1]->pages) {
    exitSession.workspaceId = workspace.id;
    exitSession.collapsed = collapsed;
  }
  for (auto doc : docs) {
    if (doc->closing || (!doc->pages && !doc->reopening))
      continue;
    SavedTab tab = doc->reopening.value_or(SavedTab{doc->path, doc->view, doc->sidebar});
    tab.selected = doc == active;
    tab.side = index(doc);
    if (!doc->reopening)
      tab.offset = doc->readingOffset();
    exitSession.tabs.push_back(std::move(tab));
  }
}
void Desk::restoreSession() {
  // Check file availability and parse the optional local pair off the UI thread.
  auto first = initial;
  first->engine.enqueue([this, first, saved = previousSession, base = home](Session &) mutable {
    std::erase_if(saved.tabs, [](const SavedTab &tab) {
      fs::path path = tab.path;
      std::error_code ec;
      return !path.is_absolute() || tab.path.starts_with(L"\\\\") ||
             path.relative_path().wstring().find(L':') != wstring::npos ||
             _wcsicmp(path.extension().c_str(), L".pdf") ||
             GetDriveTypeW(path.root_path().c_str()) == DRIVE_REMOTE ||
             !fs::is_regular_file(path, ec);
    });
    std::optional<Workspace> ws;
    if (guid(saved.workspaceId)) {
      try {
        auto local = parse(base / (saved.workspaceId + L".tandem"));
        if (local.id == saved.workspaceId)
          ws = std::move(local);
      } catch (...) {
      } // A stale workspace need not prevent opening its PDFs.
    }
    first->engine.deliver([this, first, saved = std::move(saved), ws = std::move(ws)]() mutable {
      if (!prefs.reopen || exiting || first->closing || first->checkingClose || first->loading ||
          first->pages || docs.size() != 1 || saved.tabs.empty())
        return;
      Viewer *selected = first, *sides[2]{};
      for (size_t i = 0; i < saved.tabs.size(); ++i) {
        auto v = i ? add() : first;
        if (!v)
          break;
        auto &tab = saved.tabs[i];
        if (tab.selected)
          selected = v;
        if (ws && tab.side >= 0 && !_wcsicmp(ws->paths[tab.side].c_str(), tab.path.c_str()))
          sides[tab.side] = v;
        v->reopening = tab;
      }
      if (ws && sides[0] && sides[1]) {
        workspace = std::move(*ws);
        pair[0] = sides[0];
        pair[1] = sides[1];
        restoring = true;
        activate(pair[0]);
        tandem(workspace.detached ? Separate : Split);
      }
      activate(selected);
      collapsed = pair[0] && saved.collapsed && partner(selected);
      arrange();
      // Prioritize the foreground document and keep background tabs suspended.
      selected->openFile(selected->reopening->path);
      for (auto v : docs)
        if (v != selected && v->reopening)
          v->openFile(v->reopening->path);
      activate(selected);
    });
  });
}
void Desk::position() {
  if (!pair[0] || !pair[1] || restoring)
    return;
  for (int i : {0, 1}) {
    auto v = pair[i];
    workspace.views[i] = v->view;
    workspace.paths[i] = v->path;
    if (v->image && v->image->page == v->view.page && v->painted == v->view.serial) {
      auto &f = *v->image;
      workspace.x[i] = -double(v->surface.left + f.x) / f.displayWidth;
      workspace.y[i] = -double(v->surface.top + f.y) / f.displayHeight;
    }
  }
}
void Desk::saveWorkspace(fs::path file, bool portable) {
  if (!pair[0] || !pair[1] || !pair[0]->pages || !pair[1]->pages || restoring)
    return;
  position();
  if (workspace.title.empty())
    workspace.title =
        (localName(workspace.paths[0]) + L" + " + localName(workspace.paths[1])).substr(0, 500);
  if (file.empty()) {
    if (tests || home.empty())
      return;
    file = home / (workspace.id + L".tandem");
    std::erase(savedPairs, file.wstring());
    savedPairs.insert(savedPairs.begin(), file.wstring());
    if (savedPairs.size() > 1000)
      savedPairs.pop_back();
    pairCatalog[file.wstring()] = {workspace.paths[0], workspace.paths[1]};
    store();
    menu(main);
    if (other)
      menu(other);
  }
  if (_wcsicmp(file.extension().c_str(), portable ? L".tandempdf" : L".tandem")) {
    active->status(L"Choose a file name with the Tandem extension.");
    return;
  }
  if (!portable) {
    auto v = pair[0];
    v->engine.enqueue([v, file, ws = workspace](Session &) {
      try {
        writeWorkspace(ws, file, false);
      } catch (...) {
        v->engine.deliver([v] { v->status(L"Could not save this Tandem workspace."); });
      }
    });
    return;
  }
  if (exporting)
    return;
  auto stage = file.parent_path() / (L".tandem-" + uuid());
  std::error_code ec;
  if (fs::exists(file, ec) || !fs::create_directories(stage / L"Documents", ec)) {
    MessageBoxW(main, L"Choose a new package name in a writable location.", product, MB_OK);
    return;
  }
  exporting = true;
  auto ok = std::make_shared<bool>(true);
  for (int i : {0, 1}) {
    auto v = pair[i];
    v->engine.enqueue([this, i, v, stage, file, ok, ws = workspace](Session &s) {
      auto dest = stage / L"Documents" / (ws.ids[i] + L".pdf");
      if (!brick_save_file(s.doc, utf8(dest.wstring()).c_str()))
        *ok = false;
      s.redraw = true;
      v->engine.deliver([this, ok, stage, file, ws] {
        if (++exportsDone != 2)
          return;
        exportsDone = 0;
        auto channel = pair[0];
        channel->engine.enqueue([this, ok, stage, file, ws, channel](Session &) {
          try {
            require(*ok);
            writeWorkspace(ws, stage / L"manifest.tandem", true);
            require(MoveFileW(stage.c_str(), file.c_str()) != FALSE);
          } catch (...) {
            *ok = false;
            for (auto &id : ws.ids)
              DeleteFileW((stage / L"Documents" / (id + L".pdf")).c_str());
            DeleteFileW((stage / L"manifest.tandem").c_str());
            RemoveDirectoryW((stage / L"Documents").c_str());
            RemoveDirectoryW(stage.c_str());
          }
          channel->engine.deliver([this, ok] {
            exporting = false;
            if (!tests)
              MessageBoxW(main,
                          *ok ? L"Tandem package exported."
                              : L"Export failed. Your PDFs and edits remain open.",
                          product, MB_OK);
          });
        });
      });
    });
  }
}
void Desk::importWorkspace(fs::path path) {
  if (path.empty() || exporting || docs.size() > 30)
    return;
  auto owner = active;
  owner->engine.enqueue([this, owner, path](Session &) {
    try {
      auto file = fs::is_directory(path) ? path / L"manifest.tandem" : path;
      auto ws = parse(file);
      bool package = !_wcsicmp(file.parent_path().extension().c_str(), L".tandempdf");
      if (!home.empty() && file.parent_path() != home) {
        auto local = home / (ws.id + L".tandem");
        if (fs::is_regular_file(local)) {
          auto existing = parse(local);
          auto modified = [](const Workspace &w) {
            return Object::Parse(w.original).GetNamedNumber(L"modified");
          };
          if (modified(existing) > modified(ws)) {
            ws = std::move(existing);
            package = false;
          }
        }
      }
      for (int i : {0, 1}) {
        fs::path p = ws.paths[i];
        p.make_preferred();
        if (p.wstring().starts_with(L"\\\\") ||
            p.relative_path().wstring().find(L':') != wstring::npos) {
          ws.paths[i].clear();
          continue;
        }
        if (package || !p.is_absolute()) {
          // Never follow a manifest to a device, network share, symlink or
          // sibling outside the selected package.
          if (p.has_root_path() || p.wstring().find(L':') != wstring::npos) {
            ws.paths[i].clear();
            continue;
          }
          auto base = fs::canonical(file.parent_path());
          auto child = base;
          for (const auto &part : p) {
            require(part != L"..");
            child /= part;
            auto attr = GetFileAttributesW(child.c_str());
            require(attr == INVALID_FILE_ATTRIBUTES || !(attr & FILE_ATTRIBUTE_REPARSE_POINT));
          }
          auto full = fs::weakly_canonical(child);
          auto relative = full.lexically_relative(base);
          require(!relative.empty() && *relative.begin() != L"..");
          p = full;
        }
        if (p.wstring().starts_with(L"\\\\") || _wcsicmp(p.extension().c_str(), L".pdf") ||
            !fs::is_regular_file(p))
          ws.paths[i].clear();
        else
          ws.paths[i] = p.wstring();
      }
      owner->engine.deliver([this, ws = std::move(ws)]() mutable {
        if (exporting || docs.size() > 30)
          return;
        for (int i : {0, 1})
          if (ws.paths[i].empty()) {
            if (MessageBoxW(main,
                            i ? L"Locate the missing right PDF?" : L"Locate the missing left PDF?",
                            product, MB_OKCANCEL) != IDOK)
              return;
            ws.paths[i] = dialogFile(main);
            if (ws.paths[i].empty())
              return;
            ws.fingerprints[i].clear();
          }
        if (pair[0])
          tandem(Unpair);
        auto left = active->pages || active->loading ? add() : active;
        auto right = add();
        if (!left || !right)
          return;
        workspace = std::move(ws);
        pair[0] = left;
        pair[1] = right;
        restoring = true;
        split = true;
        left->sidebar = right->sidebar = false;
        bool separate = workspace.detached;
        activate(left);
        tandem(separate ? Separate : Split);
        for (int i : {0, 1})
          pair[i]->openFile(workspace.paths[i]);
      });
    } catch (...) {
      owner->engine.deliver([this] {
        MessageBoxW(main, L"This Tandem workspace is invalid, missing, or unsupported.", product,
                    MB_OK | MB_ICONWARNING);
      });
    }
  });
}
void Desk::updatePair() {
  for (auto r : pair)
    if (r) {
      r->updateLinkButton();
      InvalidateRect(r->pane, nullptr, FALSE);
    }
}
namespace {
constexpr int markList = 70;
INT_PTR CALLBACK inspectorProc(HWND h, UINT m, WPARAM w, LPARAM l) {
  auto desk = reinterpret_cast<Desk *>(GetWindowLongPtrW(h, DWLP_USER));
  if (m == WM_INITDIALOG) {
    SetWindowLongPtrW(h, DWLP_USER, l);
    SetDlgItemTextW(h, IDOK, L"Open Selected\u2026");
    return TRUE;
  }
  if (!desk)
    return FALSE;
  auto list = GetDlgItem(h, markList);
  auto dip = [&](int n) { return MulDiv(n, GetDpiForWindow(h), 96); };
  switch (m) {
  case WM_GETMINMAXINFO:
    reinterpret_cast<MINMAXINFO *>(l)->ptMinTrackSize = {dip(320), dip(200)};
    return TRUE;
  case WM_SIZE: {
    RECT r{};
    GetClientRect(h, &r);
    MoveWindow(list, dip(16), dip(16), r.right - dip(32), r.bottom - dip(76), TRUE);
    MoveWindow(GetDlgItem(h, IDOK), (r.right - dip(188)) / 2, r.bottom - dip(48), dip(188), dip(32),
               TRUE);
    return TRUE;
  }
  case WM_CTLCOLORDLG:
  case WM_CTLCOLORLISTBOX:
    SetBkColor(HDC(w), m == WM_CTLCOLORDLG ? desk->bg : desk->side);
    SetTextColor(HDC(w), desk->fg);
    return INT_PTR(m == WM_CTLCOLORDLG ? desk->background : desk->panel);
  case WM_DRAWITEM: {
    auto &d = *reinterpret_cast<DRAWITEMSTRUCT *>(l);
    if (w != markList || d.itemID >= desk->workspace.marks.size())
      return FALSE;
    auto &mark = desk->workspace.marks[d.itemID];
    auto label = [&](const Anchor &a) {
      auto doc = desk->pair[a.id == desk->workspace.ids[0] ? 0 : 1];
      return localName(doc->path) + L" \u00b7 Page " + std::to_wstring(a.passage.page + 1);
    };
    auto title = label(mark.source);
    if (mark.target)
      title += L" \u2194 " + label(*mark.target);
    auto &excerpt = mark.note.empty() ? mark.source.passage.text : mark.note;
    bool selected = d.itemState & ODS_SELECTED;
    auto dc = d.hDC;
    int saved = SaveDC(dc);
    FillRect(dc, &d.rcItem, selected ? GetSysColorBrush(COLOR_HIGHLIGHT) : desk->panel);
    SetTextColor(dc, selected ? GetSysColor(COLOR_HIGHLIGHTTEXT) : desk->fg);
    SetBkMode(dc, TRANSPARENT);
    SelectObject(dc, desk->font);
    RECT line = d.rcItem;
    InflateRect(&line, -dip(12), -dip(5));
    auto middle = (line.top + line.bottom) / 2;
    auto bottom = line.bottom;
    line.bottom = middle;
    constexpr UINT flags = DT_NOPREFIX | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS;
    DrawTextW(dc, title.c_str(), -1, &line, flags);
    line.top = middle;
    line.bottom = bottom;
    DrawTextW(dc, excerpt.c_str(), -1, &line, flags);
    if (d.itemState & ODS_FOCUS)
      DrawFocusRect(dc, &d.rcItem);
    RestoreDC(dc, saved);
    return TRUE;
  }
  case WM_COMMAND: {
    int id = LOWORD(w), event = HIWORD(w);
    if (id == IDCANCEL) {
      DestroyWindow(h);
      return TRUE;
    }
    int row = int(SendMessageW(list, LB_GETCURSEL, 0, 0));
    if (id == markList && event == LBN_SELCHANGE) {
      EnableWindow(GetDlgItem(h, IDOK), row >= 0);
      return TRUE;
    }
    if (id == IDOK || (id == markList && event == LBN_DBLCLK)) {
      if (row >= 0 && row < int(desk->workspace.marks.size()) && !desk->exporting) {
        if (!desk->partner(desk->active))
          desk->activate(desk->pair[0]);
        desk->tandem(LinkBase + row);
      }
      return TRUE;
    }
    break;
  }
  case WM_CLOSE:
    DestroyWindow(h);
    return TRUE;
  case WM_NCDESTROY:
    desk->inspector = nullptr;
    break;
  }
  return FALSE;
}
} // namespace
void Desk::refreshInspector() {
  if (!inspector)
    return;
  BOOL flag = dark;
  DwmSetWindowAttribute(inspector, DWMWA_USE_IMMERSIVE_DARK_MODE, &flag, sizeof(flag));
  auto list = GetDlgItem(inspector, markList);
  SetWindowTheme(list, dark ? L"DarkMode_Explorer" : L"Explorer", nullptr);
  SendMessageW(list, WM_SETFONT, WPARAM(font), FALSE);
  SendMessageW(list, LB_SETITEMHEIGHT, 0,
               MulDiv(std::max(74, prefs.size * 3 + 20), GetDpiForWindow(inspector), 96));
  // Virtual rows keep even a large workspace cheap to show and refresh.
  if (int(SendMessageW(list, LB_GETCOUNT, 0, 0)) != int(workspace.marks.size())) {
    SendMessageW(list, LB_SETCOUNT, workspace.marks.size(), 0);
    SendMessageW(list, LB_SETCURSEL, -1, 0);
  }
  EnableWindow(GetDlgItem(inspector, IDOK), SendMessageW(list, LB_GETCURSEL, 0, 0) >= 0);
  SendMessageW(inspector, WM_SIZE, 0, 0);
  RedrawWindow(inspector, nullptr, nullptr, RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN);
}
void Viewer::pageLinks() {
  int i = desk->index(this);
  if (i < 0)
    return;
  auto &ws = desk->workspace;
  HMENU menu = CreatePopupMenu();
  for (int k = 0; k < int(ws.marks.size()); ++k) {
    auto &m = ws.marks[k];
    if (!m.target)
      continue;
    bool left = m.source.id == ws.ids[i];
    auto &here = left ? m.source : *m.target;
    auto &there = left ? *m.target : m.source;
    if (here.passage.page != view.page)
      continue;
    auto text = (here.passage.text.empty() ? there.passage.text : here.passage.text).substr(0, 45);
    for (auto &c : text)
      if (c < 32)
        c = L' ';
    if (text.empty())
      text = L"Page link";
    text += L"  \u2192  p. " + std::to_wstring(there.passage.page + 1);
    item(menu, LinkBase + k, menuText(text).c_str());
  }
  if (!GetMenuItemCount(menu))
    item(menu, 0, L"No links", false);
  RECT box{};
  GetWindowRect(control(LinkButton), &box);
  POINT p{box.left, box.bottom};
  desk->styleMenu(window, menu);
  int choice = TrackPopupMenu(menu, TPM_RETURNCMD, p.x, p.y, 0, window, nullptr);
  DestroyMenu(menu);
  hotMark = -1;
  InvalidateRect(pane, nullptr, FALSE);
  if (choice >= LinkBase)
    desk->tandem(choice);
}
void Desk::tandem(int id) {
  if (exporting)
    return;
  if (id == OpenPair) {
    auto p = dialogFile(main, false, L"tandem");
    if (!p.empty())
      importWorkspace(p);
    return;
  }
  if (id == Pair) {
    if (partner(active)) {
      tandem(Split);
      return;
    }
    if (docs.size() >= 32)
      return;
    if (pair[0])
      tandem(Unpair);
    auto left = active;
    if (left->finding)
      left->find(false);
    auto right = add();
    if (!right)
      return;
    workspace = {};
    workspace.id = uuid();
    workspace.ids[0] = uuid();
    workspace.ids[1] = uuid();
    pair[0] = left;
    pair[1] = right;
    left->sidebar = right->sidebar = false;
    split = true;
    collapsed = false;
    activate(left->pages ? right : left);
    tandem(Split);
    return;
  }
  if (!pair[0] || !pair[1])
    return;
  if (id == Unpair || id == Split || id == Separate) {
    if (id == Unpair)
      saveWorkspace();
    if (other && id != Separate) {
      SetParent(pair[1]->window, main);
      auto old = other;
      other = nullptr;
      DestroyWindow(old);
    }
    if (id == Unpair) {
      if (inspector)
        DestroyWindow(inspector);
      for (auto doc : pair) {
        if (doc->finding)
          doc->find(false);
        doc->scope = 0;
        doc->markIndex = -1;
      }
      pair[0] = pair[1] = nullptr;
      split = collapsed = restoring = false;
      workspace = {};
      linking.reset();
      trail.clear();
    } else {
      collapsed = false;
      workspace.detached = id == Separate;
      split = !workspace.detached;
      if (split)
        ShowWindow(main, SW_MAXIMIZE);
      else if (!other) {
        RECT r{};
        SystemParametersInfoW(SPI_GETWORKAREA, 0, &r, 0);
        int w = (r.right - r.left) / 2, h = r.bottom - r.top;
        other = CreateWindowExW(0, L"LudicrousPDF", product, WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
                                r.left + w, r.top, w, h, nullptr, nullptr, instance, this);
        if (other) {
          menu(other);
          DragAcceptFiles(other, TRUE);
          SetParent(pair[1]->window, other);
          ShowWindow(main, SW_RESTORE);
          MoveWindow(main, r.left, r.top, w, h, TRUE);
          ShowWindow(other, SW_SHOW);
        } else {
          workspace.detached = false;
          split = true;
        }
      }
    }
    arrange();
    refresh();
    for (auto v : docs)
      if (v->visible)
        v->layout();
    return;
  }
  auto v = active;
  auto peer = partner(v);
  if (!peer)
    return;
  if (id == SwitchPane) {
    activate(peer);
    return;
  }
  if (id == ClosePane || id == Collapse) {
    if (id == ClosePane && !collapsed)
      activate(peer);
    collapsed = !collapsed;
    arrange();
    return;
  }
  if (id == CancelLink) {
    linking.reset();
    updatePair();
    return;
  }
  if (id == OtherFind || id == BothFind) {
    auto text = v->state.flags & 1 ? v->state.fieldText : v->state.selection.text;
    if (text.empty())
      text = labelText(v->search);
    if (text.empty())
      return;
    v->find(true, text.substr(0, 512), id == BothFind ? 2 : 1);
    return;
  }
  if (!v->pages || !peer->pages)
    return;
  auto anchor = [&](bool page) {
    Passage passage =
        page || !v->state.selection.length ? Passage{v->view.page} : v->state.selection;
    if (passage.rects.size() > 512)
      passage.rects.resize(512);
    if (passage.text.size() > 2000)
      passage.text.resize(2000);
    return Anchor{workspace.ids[index(v)], passage};
  };
  if (id == LinkPage || id == LinkStart) {
    if (id == LinkStart && !v->state.selection.length)
      return;
    linking = anchor(id == LinkPage);
    for (auto doc : pair) {
      doc->markIndex = -1;
      if (doc->finding)
        doc->find(false);
    }
    collapsed = false;
    peer->clearPassage();
    activate(peer);
    arrange();
    updatePair();
    return;
  }
  if (id == LinkFinish) {
    if (!linking || linking->id == workspace.ids[index(v)] || workspace.marks.size() >= 10000)
      return;
    Mark m;
    m.id = uuid();
    m.created = appleTime();
    m.source = *linking;
    m.target = anchor(false);
    linking.reset();
    workspace.marks.push_back(std::move(m));
    for (auto doc : pair)
      doc->clearPassage();
    updatePair();
  } else if (id == DeleteLink) {
    int k = v->markIndex;
    if (k < 0 || k >= int(workspace.marks.size()) || !workspace.marks[k].target)
      return;
    workspace.marks.erase(workspace.marks.begin() + k);
    for (auto doc : pair) {
      doc->markIndex = -1;
      doc->hotMark = -1;
      doc->destination.reset();
    }
    updatePair();
  } else if (id == LinkBack) {
    if (trail.empty())
      return;
    auto last = trail.back();
    trail.pop_back();
    auto reader = pair[last.side];
    collapsed = false;
    activate(reader);
    arrange();
    auto serial = reader->view.serial;
    reader->view = last.view;
    reader->view.serial = serial;
    reader->destination.reset();
    reader->restore = {{last.x, last.y}};
    reader->pageText();
    reader->updateButtons();
    reader->request();
    return;
  } else if (id == LinkList) {
    if (!inspector)
      inspector =
          CreateDialogParamW(instance, MAKEINTRESOURCEW(13), main, inspectorProc, LPARAM(this));
    if (inspector) {
      refreshInspector();
      ShowWindow(inspector, SW_SHOWNORMAL);
      SetActiveWindow(inspector);
      SetFocus(GetDlgItem(inspector, markList));
    }
    return;
  } else if (id >= LinkBase && id < LinkBase + int(workspace.marks.size())) {
    auto &m = workspace.marks[id - LinkBase];
    if (trail.size() >= 100)
      trail.pop_front();
    position();
    int side = index(v);
    trail.push_back({side, v->view, workspace.x[side], workspace.y[side]});
    v->markIndex = -1;
    v->showActions();
    follow(m.target && m.source.id == workspace.ids[index(v)] ? *m.target : m.source);
    return;
  } else if (id == SavePair || id == ExportPair) {
    bool package = id == ExportPair;
    auto path = dialogFile(v->frame(), true, package ? L"tandempdf" : L"tandem",
                           package ? L"Workspace.tandempdf" : L"Workspace.tandem");
    if (!path.empty())
      saveWorkspace(path, package);
    return;
  }
  refreshInspector();
  for (auto r : pair)
    InvalidateRect(r->pane, nullptr, FALSE);
  saveWorkspace();
}

namespace {
struct Internet {
  HINTERNET h;
  ~Internet() {
    if (h)
      WinHttpCloseHandle(h);
  }
};
int latestWindows() {
  Internet session{
      WinHttpOpen(L"LudicrousPDF/0.3.0", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, nullptr, nullptr, 0)};
  require(session.h);
  WinHttpSetTimeouts(session.h, 3000, 3000, 4000, 5000);
  Internet host{WinHttpConnect(session.h, L"api.github.com", INTERNET_DEFAULT_HTTPS_PORT, 0)};
  Internet request{WinHttpOpenRequest(host.h, L"GET",
                                      L"/repos/3digitdev/ludicrous-pdf/releases?per_page=20",
                                      nullptr, nullptr, nullptr, WINHTTP_FLAG_SECURE)};
  require(request.h && WinHttpSendRequest(request.h, nullptr, 0, nullptr, 0, 0, 0) &&
          WinHttpReceiveResponse(request.h, nullptr));
  DWORD status = 0, n = sizeof(status);
  require(WinHttpQueryHeaders(request.h, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                              nullptr, &status, &n, nullptr) &&
          status == 200);
  std::string body;
  char block[8192];
  do {
    require(WinHttpReadData(request.h, block, sizeof(block), &n));
    body.append(block, n);
    require(body.size() < 2000000);
  } while (n);
  for (auto record : Array::Parse(wide(body))) {
    auto release = record.GetObject();
    if (release.GetNamedBoolean(L"draft") || release.GetNamedBoolean(L"prerelease"))
      continue;
    auto tag = stringOf(release, L"tag_name");
    int major, minor, patch;
    auto first = tag.find_first_of(L"0123456789");
    if (first == wstring::npos ||
        swscanf_s(tag.c_str() + first, L"%d.%d.%d", &major, &minor, &patch) != 3)
      continue;
    if (std::tuple(major, minor, patch) <= std::tuple(0, 3, 0))
      continue;
    for (auto asset : release.GetNamedArray(L"assets")) {
      auto name = stringOf(asset.GetObject(), L"name");
      std::transform(name.begin(), name.end(), name.begin(), towlower);
      if (name.ends_with(L".exe") || name.ends_with(L".msi") || name.ends_with(L".msix") ||
          (name.ends_with(L".zip") && name.find(L"win") != wstring::npos))
        return 1;
    }
  }
  return 0;
}
} // namespace
void Desk::updateTimer() {
  KillTimer(main, 23);
  if (prefs.updates && !tests)
    SetTimer(main, 23, 3600000, nullptr);
}
void Desk::checkUpdates(bool manual) {
  if (tests || checking.exchange(true))
    return;
  if (updater.joinable())
    updater.join();
  updater = std::thread([this, manual, h = main] {
    int result = -1;
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    try {
      result = latestWindows();
    } catch (...) {
    }
    CoUninitialize();
    if (manual || result == 1)
      PostMessageW(h, updateResult, manual, result);
    checking = false;
  });
}
