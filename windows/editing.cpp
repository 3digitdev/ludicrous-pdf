#include "viewer.h"
#include <shellapi.h>
#include <cmath>

namespace {
const uint16_t *u16(const wstring &s) {
  return reinterpret_cast<const uint16_t *>(s.c_str());
}
bool clipboard(HWND owner, const wstring &text) {
  if (text.empty())
    return false;
  size_t bytes = (text.size() + 1) * sizeof(wchar_t);
  auto mem = GlobalAlloc(GMEM_MOVEABLE, bytes);
  if (!mem)
    return false;
  auto data = GlobalLock(mem);
  if (!data) {
    GlobalFree(mem);
    return false;
  }
  memcpy(data, text.c_str(), bytes);
  GlobalUnlock(mem);
  bool ok = false;
  if (OpenClipboard(owner)) {
    ok = EmptyClipboard() && SetClipboardData(CF_UNICODETEXT, mem);
    CloseClipboard();
  }
  if (!ok)
    GlobalFree(mem);
  return ok;
}
wstring paste(HWND owner) {
  wstring out;
  if (OpenClipboard(owner)) {
    if (auto mem = GetClipboardData(CF_UNICODETEXT)) {
      if (auto p = static_cast<const wchar_t *>(GlobalLock(mem))) {
        out.assign(p, wcsnlen(p, std::min<size_t>(32768, GlobalSize(mem) / 2)));
        GlobalUnlock(mem);
      }
    }
    CloseClipboard();
  }
  return out;
}
BrickRect normalized(BrickRect r, const Tile &t, int turn) {
  double w = t.points.width, h = t.points.height;
  if (turn % 2)
    std::swap(w, h);
  double x = r.x / w, y = 1 - (r.y + r.height) / h, a = r.width / w, b = r.height / h;
  switch (turn) {
  case 1:
    return {1 - y - b, x, b, a};
  case 2:
    return {1 - x - a, 1 - y - b, a, b};
  case 3:
    return {y, 1 - x - a, b, a};
  default:
    return {x, y, a, b};
  }
}
bool contains(BrickRect r, double x, double y) {
  return x >= r.x && y >= r.y && x <= r.x + r.width && y <= r.y + r.height;
}
void showPassage(Viewer &v, const Passage &p) {
  if (p.page != v.view.page)
    v.navigate(p.page);
  v.destination = p;
  if (v.image && v.image->page == p.page && !p.rects.empty()) {
    auto &f = *v.image;
    auto r = normalized(p.rects[0], f, v.view.rotation);
    v.offsetX = int(f.span / 2 - f.x - (r.x + r.width / 2) * f.displayWidth);
    v.offsetY = int(f.row / 2 - (r.y + r.height / 2) * f.displayHeight);
    v.resetScroll = false;
  }
  InvalidateRect(v.pane, nullptr, FALSE);
}
} // namespace
void Session::resetSelection() {
  selection = {};
  anchor = -1;
  word = field = false;
}
void Session::select(int first, int length) {
  selection = {view.page, first, std::clamp(length, 0, 32768)};
  if (selection.length <= 0)
    return;
  if (brick_edit_state(doc).flags & 64)
    selection.text = Buffer{brick_text_content(doc, first, selection.length)}.text();
  selection.rects = Buffer{brick_text_rects(doc, first, selection.length)}.items<BrickRect>();
}
SnapshotState Session::state() {
  SnapshotState st;
  if (!doc)
    return st;
  st.flags = brick_edit_state(doc).flags;
  st.dirty = brick_dirty(doc);
  st.selection = selection;
  if (st.flags & 4)
    st.fieldText = Buffer{brick_selected_text(doc)}.text();
  st.undo = st.flags & 1 ? (st.flags & 8) != 0 : !undo.empty();
  st.redo = st.flags & 1 ? (st.flags & 16) != 0 : !redo.empty();
  return st;
}
void Session::change(Change c) {
  redo.clear();
  if (undo.size() == 32)
    undo.pop_front();
  undo.push_back(std::move(c));
  redraw = true;
}
bool Session::replay(bool reverse) {
  auto &from = reverse ? undo : redo;
  auto &to = reverse ? redo : undo;
  if (from.empty())
    return false;
  auto &c = from.back();
  auto &value = reverse ? c.before : c.after;
  auto &was = reverse ? c.after : c.before;
  bool ok =
      was ? brick_edit_annotation(doc, c.page, u16(c.id), value ? u16(*value) : nullptr, !value)
          : value && brick_add_highlight_on_page(doc, c.page, c.rects.data(), int(c.rects.size()),
                                                 u16(*value), u16(c.id));
  if (ok) {
    to.push_back(std::move(c));
    from.pop_back();
    redraw = true;
  }
  return ok;
}
void Viewer::showActions() {
  int side = desk->index(this);
  bool enabled =
      side >= 0 && desk->active == this && !desk->linking && image && !desk->exporting && !closing;
  bool link = enabled && markIndex >= 0 && markIndex < int(desk->workspace.marks.size()) &&
              desk->workspace.marks[markIndex].target;
  bool selected = enabled && !link && !selecting && state.selection.page == view.page &&
                  !state.selection.rects.empty();
  POINT anchor = actionPoint;
  if (selected) {
    auto &f = *image;
    auto r = normalized(state.selection.rects.back(), f, view.rotation);
    anchor = {LONG(surface.left + f.x + (r.x + r.width / 2) * f.displayWidth),
              LONG(surface.top + f.y + (r.y + r.height) * f.displayHeight)};
  }
  if (link) {
    auto &mark = desk->workspace.marks[markIndex];
    auto &to = mark.source.id == desk->workspace.ids[side] ? *mark.target : mark.source;
    auto title = L"Jump to link (p." + std::to_wstring(to.passage.page + 1) + L")";
    if (labelText(control(JumpLink)) != title)
      SetDlgItemTextW(window, JumpLink, title.c_str());
  }
  RECT area{};
  GetClientRect(pane, &area);
  if (!PtInRect(&area, anchor))
    selected = link = false;
  int total = dip(link ? 266 : expandedActions ? 314 : 152);
  int left = std::clamp(int(anchor.x) - total / 2, dip(3),
                        std::max(dip(3), int(area.right) - total - dip(3)));
  int top = anchor.y + dip(8);
  if (top + dip(40) > area.bottom)
    top = std::max(0, int(anchor.y) - dip(58));
  POINT origin{left, top};
  MapWindowPoints(pane, window, &origin, 1);
  int used = 0;
  auto place = [&](int id, bool show, int width) {
    HWND h = control(id);
    if (!show) {
      if (GetWindowLongPtrW(h, GWL_STYLE) & WS_VISIBLE)
        ShowWindow(h, SW_HIDE);
      return;
    }
    int actual = MulDiv(dip(width), std::max(1, std::min(total, int(area.right) - dip(6))), total);
    RECT current{};
    GetWindowRect(h, &current);
    MapWindowPoints(nullptr, window, (POINT *)&current, 2);
    if (current.left != origin.x + used || current.top != origin.y ||
        current.right - current.left != actual || !(GetWindowLongPtrW(h, GWL_STYLE) & WS_VISIBLE))
      SetWindowPos(h, HWND_TOP, origin.x + used, origin.y, actual, dip(34),
                   SWP_SHOWWINDOW | SWP_NOACTIVATE);
    used += actual;
  };
  place(SelectionLink, selected, 110);
  place(MoreActions, selected && !expandedActions, 42);
  place(SelectionCopy, selected && expandedActions, 62);
  place(SelectionFind, selected && expandedActions, 142);
  place(JumpLink, link, 163);
  place(RemoveLink, link, 103);
}
void Viewer::refreshState(SnapshotState s) {
  bool changed = state.dirty != s.dirty;
  state = std::move(s);
  updateLinkButton();
  if (changed) {
    desk->refresh();
    updateButtons();
  }
  InvalidateRect(pane, nullptr, FALSE);
}
void Viewer::input(int kind, int code, int flags) {
  if (!pages || loading || closing || (!(state.flags & 1) && !waitingFocus))
    return;
  dirtyPending = true;
  if (!engine.enqueue([this, kind, code, flags](Session &s) {
        if (s.doc && (brick_edit_state(s.doc).flags & 1)) {
          brick_input(s.doc, kind, 0, 0, code, flags);
          s.redraw = true;
          engine.publish(s);
        }
        engine.deliver([this] { dirtyPending = false; });
      }))
    status(L"Input queue full. Please retry.");
}
void Viewer::pointer(int kind, POINT p, int modifiers) {
  if (!image || loading || closing)
    return;
  auto &f = *image;
  int px = p.x - surface.left, py = p.y - surface.top;
  Tile *t = &f;
  for (auto &other : f.adjacent)
    if (px >= other.x && px < other.x + other.displayWidth && py >= other.y &&
        py < other.y + other.displayHeight)
      t = &other;
  double x = double(px - t->x) / t->displayWidth, y = double(py - t->y) / t->displayHeight;
  if (kind == 1 || kind == 6) {
    destination.reset();
    annotation = -1;
    markIndex = -1;
    expandedActions = false;
    showActions();
    if (t->page != view.page) {
      navigate(t->page);
      if (t->y) {
        offsetY += t->y + (t->displayHeight - f.row) / 2;
        resetScroll = false;
      }
    }
    int index = desk->index(this);
    if (index >= 0 && kind == 1 && !desk->linking)
      for (size_t k = 0; k < desk->workspace.marks.size(); ++k) {
        auto &mark = desk->workspace.marks[k];
        if (!mark.target)
          continue;
        for (auto a : {&mark.source, mark.target ? &*mark.target : nullptr}) {
          if (!a || a->id != desk->workspace.ids[index] || a->passage.page != t->page)
            continue;
          for (auto r : a->passage.rects)
            if (contains(normalized(r, *t, view.rotation), x, y)) {
              markIndex = int(k);
              selecting = false;
              actionPoint = p;
              if (modifiers & MK_CONTROL) {
                markIndex = -1;
                desk->tandem(LinkBase + int(k));
              } else
                showActions();
              return;
            }
        }
      }
    if (t == &f)
      for (auto &a : f.annotations)
        if (contains(a.rect, x, y)) {
          annotation = a.index;
          selecting = false;
          InvalidateRect(pane, nullptr, FALSE);
          if (kind == 6)
            editNote(false);
          return;
        }
    waitingFocus = true;
  }
  int page = t->page;
  int flags = ((modifiers & MK_SHIFT) ? 1 : 0) | ((modifiers & MK_CONTROL) ? 2 : 0) |
              ((modifiers & MK_LBUTTON) ? 64 : 0);
  engine.enqueue(
      [this, x, y, kind, flags, page](Session &s) {
        auto d = s.doc;
        if (!d)
          return;
        if ((kind == 1 || kind == 6) && page != s.view.page) {
          if (!brick_select_page(d, page))
            return;
          s.view.page = page;
          s.resetSelection();
        }
        auto loc = brick_page_point(d, x, y);
        if (kind == 1 || kind == 6) {
          bool extend = (flags & 1) && s.anchor >= 0;
          int start = s.anchor;
          s.resetSelection();
          s.field = brick_field_type(d, loc.x, loc.y) >= 0;
          if (!s.field) {
            if (brick_edit_state(d).flags & 1) {
              brick_commit(d);
              s.redraw = true;
            }
            int hit = brick_text_hit(d, x, y);
            s.anchor = extend ? start : hit;
            if (extend && hit >= 0)
              s.select(std::min(hit, start), std::abs(hit - start) + 1);
            else if (kind == 6 && hit >= 0) {
              auto range = brick_text_word(d, hit);
              s.word = true;
              s.anchor = range.start;
              s.select(range.start, range.length);
            }
          }
        }
        if (s.field) {
          brick_input(d, kind, loc.x, loc.y, 0, flags);
          s.redraw = true;
        } else if (kind == 0 || kind == 2) {
          int hit = brick_text_hit(d, x, y);
          if (!s.word && hit >= 0 && s.anchor >= 0 && hit != s.anchor)
            s.select(std::min(hit, s.anchor), std::abs(hit - s.anchor) + 1);
          if (kind == 2 && s.selection.length == 0) {
            int dest = brick_link_page(d, loc.x, loc.y);
            auto url = Buffer{brick_link_uri(d, loc.x, loc.y)}.text();
            if (dest >= 0)
              engine.deliver([this, dest] { navigate(dest); });
            else if (!url.empty())
              engine.deliver([this, url] { external(url); });
          }
        }
        engine.publish(s);
        if (kind == 1 || kind == 6)
          engine.deliver([this] { waitingFocus = false; });
      },
      kind == 0 ? Engine::Move : Engine::Ordered);
}
void Viewer::external(wstring url, bool browser) {
  if (url.size() > 8192 || url.find_first_of(L"\r\n\t") != wstring::npos)
    return;
  if (_wcsnicmp(url.c_str(), L"https://", 8) && _wcsnicmp(url.c_str(), L"http://", 7))
    return;
  if (browser || desk->prefs.links) {
    auto question = (browser ? L"Send this search to Google?\n\n"
                             : L"Open this link in your default browser?\n\n") +
                    url;
    if (MessageBoxW(frame(), question.c_str(), product,
                    MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2) != IDYES)
      return;
  }
  ShellExecuteW(frame(), L"open", url.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
}
void Viewer::action(int id, wstring text) {
  HWND h = GetFocus();
  if (editControl(h) && id >= Undo && id <= Deselect) {
    if (id == SelectAll || id == Deselect)
      SendMessageW(h, EM_SETSEL, id == SelectAll ? 0 : -1, -1);
    else
      SendMessageW(h,
                   id == Cut          ? WM_CUT
                   : id == Paste      ? WM_PASTE
                   : id == Copy       ? WM_COPY
                   : id == DeleteText ? WM_CLEAR
                                      : WM_UNDO,
                   0, 0);
    return;
  }
  auto selected = state.flags & 1 ? state.fieldText : state.selection.text;
  if (id == SearchSelection) {
    if (!selected.empty())
      find(true, selected.substr(0, 512), 0);
    return;
  }
  if (id == Browser) {
    if (selected.empty())
      return;
    wstring url = L"https://www.google.com/search?q=";
    for (unsigned char c : utf8(selected.substr(0, 600))) {
      if (isalnum(c) || c == '-' || c == '_')
        url += wchar_t(c);
      else {
        wchar_t esc[4];
        swprintf_s(esc, L"%%%02X", unsigned(c));
        url += esc;
      }
    }
    external(url, true);
    return;
  }
  if (id == Highlight || id == Note) {
    if (!state.selection.length || !(state.flags & 128))
      return;
    if (id == Note) {
      auto note = prompt(frame(), L"Add Note", L"");
      if (!note)
        return;
      text = *note;
    }
    highlight(text);
    return;
  }
  if (id == EditNote || id == DeleteNote) {
    editNote(id == DeleteNote);
    return;
  }
  if (id == Paste)
    text = paste(window);
  if (id == Copy || id == Cut) {
    if (!clipboard(window, selected) || id == Copy)
      return;
    if (!(state.flags & 4))
      return;
  }
  if (id == Deselect) {
    markIndex = -1;
    expandedActions = false;
    annotation = -1;
    destination.reset();
  }
  engine.enqueue([this, id, text = std::move(text)](Session &s) {
    auto d = s.doc;
    if (!d)
      return;
    int flags = brick_edit_state(d).flags;
    if (id == CopyPage) {
      if (flags & 64) {
        auto copied = Buffer{brick_text_content(d, 0, 32768)}.text();
        engine.deliver([this, copied] { clipboard(window, copied); });
      }
    } else if (id == Deselect) {
      s.resetSelection();
      if (flags & 1) {
        brick_commit(d);
        s.redraw = true;
      }
    } else if (id == SelectAll) {
      if (flags & 1) {
        brick_select_all(d);
        s.redraw = true;
      } else {
        s.anchor = 0;
        s.select(0, brick_text_count(d));
      }
    } else if (id == Undo || id == Redo) {
      if (flags & 1)
        s.redraw |= id == Undo ? brick_undo(d) != 0 : brick_redo(d) != 0;
      else
        s.replay(id == Undo);
    } else if ((flags & 2) &&
               ((id == Paste && !text.empty()) ||
                ((flags & 32) && (id == DeleteText || (id == Cut && (flags & 4)))))) {
      brick_replace_selection(d, u16(text));
      s.redraw = true;
    }
    engine.publish(s);
  });
}
void Viewer::highlight(wstring note) {
  auto selection = state.selection;
  if (selection.rects.empty())
    return;
  engine.enqueue([this, selection, note](Session &s) {
    auto id = uuid();
    if (brick_add_highlight_on_page(s.doc, selection.page, selection.rects.data(),
                                    int(selection.rects.size()), u16(note), u16(id))) {
      s.change({selection.page, id, selection.rects, std::nullopt, note});
      s.resetSelection();
      engine.publish(s);
    } else
      engine.deliver([this] { status(L"Highlighting is unavailable in this document."); });
  });
}
void Viewer::editNote(bool remove) {
  if (annotation < 0 || !image)
    return;
  int index = annotation, page = view.page;
  wstring name;
  for (auto &a : image->annotations)
    if (a.index == index) {
      if (!a.editable)
        return;
      name = wide(a.identifier);
      break;
    }
  engine.enqueue([this, index, page, name, remove](Session &s) {
    if (s.view.page != page)
      return;
    Buffer b{brick_annotation_note(s.doc, index)};
    if (b.data.width < 0)
      return;
    engine.deliver([this, page, index, name, remove, old = b.text()] {
      if (view.page != page || annotation != index)
        return;
      std::optional<wstring> value;
      if (remove) {
        if (MessageBoxW(frame(), L"Delete this annotation?", product, MB_YESNO | MB_DEFBUTTON2) !=
            IDYES)
          return;
      } else {
        value = prompt(frame(), L"Edit Note", old);
        if (!value || *value == old)
          return;
      }
      annotation = -1;
      engine.enqueue([this, page, index, name, value, old](Session &s) {
        if (s.view.page != page ||
            !brick_update_annotation(s.doc, index, value ? u16(*value) : nullptr, !value))
          return;
        auto it = std::find_if(s.undo.rbegin(), s.undo.rend(),
                               [&](auto &a) { return !name.empty() && a.id == name; });
        if (it != s.undo.rend())
          s.change({page, name, it->rects, old, value});
        else {
          s.redo.clear();
          s.redraw = true;
        }
        engine.publish(s);
      });
    });
  });
}
void Viewer::save(bool closeAfter) {
  if (saving || !pages)
    return;
  auto to = dialogFile(frame(), true, L"pdf", fs::path(path).stem().wstring() + L" - Copy.pdf");
  saveTo(std::move(to), closeAfter);
}
void Viewer::saveTo(wstring to, bool closeAfter) {
  bool resumeExit = closeAfter && desk->exiting;
  if (closeAfter)
    desk->exiting = false;
  auto abortSave = [&] {
    if (closeAfter)
      desk->cancelExit();
  };
  if (to.empty() || saving || !pages) {
    abortSave();
    return;
  }
  if (_wcsicmp(fs::path(to).extension().c_str(), L".pdf")) {
    abortSave();
    status(L"Choose a .pdf file for this copy.");
    return;
  }
  for (auto *v : desk->docs)
    if (!_wcsicmp(v->path.c_str(), to.c_str())) {
      abortSave();
      status(L"Choose a different destination from an open PDF.");
      return;
    }
  saving = true;
  status(L"Saving copy\u2026");
  if (!engine.enqueue([this, to, closeAfter, resumeExit](Session &s) {
        bool ok = brick_save_file(s.doc, utf8(to).c_str());
        if (ok)
          brick_mark_saved(s.doc);
        s.redraw = true;
        engine.publish(s);
        engine.deliver([this, ok, closeAfter, resumeExit] {
          saving = false;
          status(ok ? L"Copy saved." : L"Could not save this copy. Your changes are still open.");
          if (!ok && closeAfter)
            desk->cancelExit();
          if (ok && closeAfter) {
            desk->exiting = resumeExit;
            desk->close(this);
          }
        });
      })) {
    saving = false;
    abortSave();
    status(L"Please retry when the document is ready.");
  }
}

void Viewer::reveal(const Passage &p) {
  showPassage(*this, p);
}
// Insert only expanded branches. TVI_FIRST avoids quadratic sibling scans
// in the native tree when an outline has thousands of entries.
void Viewer::expandBranch(HTREEITEM parent, int index) {
  if (index < 0 || index >= int(branches.size()))
    return;
  auto &entries = bookMode ? desk->bookmarks[path] : outline;
  auto &items = branches[index];
  for (auto it = items.rbegin(); it != items.rend(); ++it) {
    int i = *it;
    if (i >= int(entries.size()))
      continue;
    TVINSERTSTRUCTW node{};
    node.hParent = parent;
    node.hInsertAfter = TVI_FIRST;
    node.item.mask = TVIF_TEXT | TVIF_PARAM | TVIF_CHILDREN;
    node.item.pszText = entries[i].title.data();
    node.item.lParam = i;
    node.item.cChildren = !branches[i + 1].empty();
    TreeView_InsertItem(tree, &node);
  }
}
void Viewer::fillTree() {
  bool redraw = IsWindowVisible(tree);
  if (redraw)
    SendMessageW(tree, WM_SETREDRAW, FALSE, 0);
  TreeView_DeleteAllItems(tree);
  auto &entries = bookMode ? desk->bookmarks[path] : outline;
  branches.clear();
  branches.resize(entries.size() + 1);
  for (int i = 0; i < int(entries.size()); ++i) {
    auto parent = entries[i].parent;
    branches[parent >= 0 && parent < i ? parent + 1 : 0].push_back(i);
  }
  expandBranch(TVI_ROOT, 0);
  if (redraw)
    SendMessageW(tree, WM_SETREDRAW, TRUE, 0);
  InvalidateRect(tree, nullptr, TRUE);
  for (int id : {Contents, Marks})
    InvalidateRect(control(id), nullptr, TRUE);
}
void Viewer::bookmark(int id) {
  auto &entries = desk->bookmarks[path];
  if (id == AddBookmark) {
    if (entries.size() >= 1000)
      return;
    auto name = prompt(frame(), L"Add Bookmark", L"Page " + std::to_wstring(view.page + 1), 256);
    if (!name || name->empty())
      return;
    entries.push_back({*name, view.page});
  } else {
    TVITEMW t{};
    t.mask = TVIF_PARAM;
    t.hItem = TreeView_GetSelection(tree);
    if (!bookMode || !t.hItem || !TreeView_GetItem(tree, &t) || size_t(t.lParam) >= entries.size())
      return;
    if (id == RenameMark) {
      auto name = prompt(frame(), L"Rename Bookmark", entries[t.lParam].title, 256);
      if (!name || name->empty())
        return;
      entries[t.lParam].title = *name;
    } else
      entries.erase(entries.begin() + t.lParam);
  }
  if (finding)
    find(false);
  bookMode = sidebar = true;
  desk->store();
  fillTree();
  layout();
}
namespace {
struct ScanTask : std::enable_shared_from_this<ScanTask> {
  Viewer *owner;
  Engine *engine;
  unsigned token;
  int start, count, cursor = 0, found = 0;
  bool exact, remote;
  wstring query;
  std::vector<Passage> batch;
  std::chrono::steady_clock::time_point lastDelivery{};
  void next() {
    engine->enqueue([self = shared_from_this()](Session &s) { self->step(s); }, Engine::Scan);
  }
  void step(Session &s) {
    if (engine->searchToken != token || !s.doc)
      return;
    int page = (start + cursor++) % count;
    auto data = Buffer{brick_search_page(s.doc, page, u16(query), exact, 5000 - found)}
                    .items<BrickSearchRect>();
    for (auto &r : data) {
      if (batch.empty() || batch.back().page != page || batch.back().start != r.start) {
        if (found == 5000)
          break;
        wstring text(reinterpret_cast<const wchar_t *>(r.context),
                     std::clamp(r.context_length, 0, 383));
        for (auto &c : text)
          if (c < 32)
            c = L' ';
        batch.push_back(
            {page, r.start, r.length, std::move(text), {}, r.match_offset, r.match_length});
        ++found;
      }
      if (batch.back().rects.size() < 32)
        batch.back().rects.push_back(r.rect);
    }
    bool done = cursor == count || found >= 5000;
    // Deliver the first hit immediately, then group short pages to avoid
    // repainting the search drawer for every individual page.
    auto now = std::chrono::steady_clock::now();
    if (done || (!batch.empty() &&
                 (batch.size() >= 64 || now - lastDelivery >= std::chrono::milliseconds(80)))) {
      lastDelivery = now;
      engine->deliver(
          [v = owner, batch = std::move(batch), id = token, done, remote = remote]() mutable {
            if (v->engine.searchToken != id)
              return;
            auto panel = remote ? v->desk->partner(v) : v;
            if (panel && panel->finding && !panel->closing)
              panel->acceptHits(v, std::move(batch), done);
          });
      batch.clear();
    }
    if (!done && engine->searchToken == token)
      next();
  }
};
} // namespace
Viewer *Viewer::findPanel() {
  auto peer = desk->partner(this);
  return !finding && peer && peer->finding ? peer : this;
}
int Viewer::resultCount() {
  auto peer = desk->partner(this);
  return int(hits.size() + (peer ? peer->hits.size() : 0));
}
const Passage *Viewer::resultAt(int row, Viewer *&source) {
  if (row < 0)
    return nullptr;
  source = this;
  if (row >= int(hits.size())) {
    row -= int(hits.size());
    source = desk->partner(this);
  }
  return source && row < int(source->hits.size()) ? &source->hits[row] : nullptr;
}
void Viewer::resetSearch() {
  KillTimer(window, 2);
  for (auto doc : {this, desk->partner(this)})
    if (doc) {
      ++doc->engine.searchToken;
      doc->hits.clear();
      doc->destination.reset();
      InvalidateRect(doc->pane, nullptr, FALSE);
    }
  pausedSearch = false;
  limited = false;
  pendingScans = 0;
  hitIndex = -1;
  SendMessageW(list, LB_RESETCONTENT, 0, 0);
  updateSearch();
}
void Viewer::find(bool show, wstring text, int target) {
  auto peer = desk->partner(this);
  if (show && peer && peer->finding) {
    if (target < 0) {
      text = labelText(peer->search);
      target = peer->scope == 2 ? 2 : 1 - peer->scope;
      CheckDlgButton(window, MatchCase, IsDlgButtonChecked(peer->window, MatchCase));
    }
    peer->find(false);
  }
  if (!peer)
    scope = 0;
  else if (target >= 0)
    scope = target;
  if (show && finding && target < 0 && text.empty()) {
    SetFocus(search);
    SendMessageW(search, EM_SETSEL, 0, -1);
    return;
  }
  finding = show;
  if (!text.empty() || target >= 0)
    SetWindowTextW(search, text.c_str());
  if (!show)
    resetSearch();
  layout();
  if (show) {
    SetFocus(search);
    SendMessageW(search, EM_SETSEL, 0, -1);
    scan();
  } else if (visible)
    SetFocus(window);
}
void Viewer::scan() {
  resetSearch();
  auto peer = desk->partner(this);
  if (!peer)
    scope = 0;
  for (int i = ScopeThis; i <= ScopeBoth; ++i)
    InvalidateRect(control(i), nullptr, FALSE);
  bool both = peer && scope == 2;
  SendMessageW(list, LB_SETITEMHEIGHT, 0,
               dip(desk->prefs.size * (both ? 4 : 3) + (both ? 40 : 33)));
  auto query = labelText(search);
  if (query.empty() || !pages || !visible || !finding)
    return;
  if (scope && desk->collapsed) {
    desk->collapsed = false;
    desk->arrange();
  }
  for (auto doc : {this, peer}) {
    if (!doc || !doc->pages || doc->closing || doc->loading)
      continue;
    if ((scope == 1 && doc == this) || (scope == 0 && doc != this))
      continue;
    auto task = std::make_shared<ScanTask>();
    task->owner = doc;
    task->engine = &doc->engine;
    task->remote = doc != this;
    task->token = doc->engine.searchToken;
    task->start = doc->view.page;
    task->count = doc->pages;
    task->query = query;
    task->exact = IsDlgButtonChecked(window, MatchCase) == BST_CHECKED;
    ++pendingScans;
    task->next();
  }
  updateSearch();
}
void Viewer::updateSearch() {
  int count = resultCount();
  EnableWindow(control(FindPrev), count > 0);
  EnableWindow(control(FindNext), count > 0);
  wstring label;
  if (count)
    label = std::to_wstring(hitIndex + 1) + L"/" + std::to_wstring(count) +
            (limited        ? L"+"
             : pendingScans ? L"\u2026"
                            : L"");
  else if (pausedSearch)
    label = L"Paused";
  else if (pendingScans)
    label = L"Searching\u2026";
  else if (finding && !labelText(search).empty())
    label = L"No results";
  SetDlgItemTextW(window, FindStatus, label.c_str());
}
void Viewer::acceptHits(Viewer *source, std::vector<Passage> batch, bool done) {
  bool first = hitIndex < 0;
  int at = source == this ? int(hits.size()) : resultCount();
  if (hitIndex >= at)
    hitIndex += int(batch.size());
  bool visibleHit = false;
  for (auto &hit : batch) {
    if (auto &frame = source->image; frame && !visibleHit)
      visibleHit =
          frame->page == hit.page || std::any_of(frame->adjacent.begin(), frame->adjacent.end(),
                                                 [&](const Tile &t) { return t.page == hit.page; });
    source->hits.push_back(std::move(hit));
  }
  if (!batch.empty()) {
    // The list draws directly from both hit vectors. Preserve the selected
    // match and the user's scroll position as the first PDF gains rows.
    int top = int(SendMessageW(list, LB_GETTOPINDEX, 0, 0));
    if (top >= at && at > 0)
      top += int(batch.size());
    SendMessageW(list, LB_SETCOUNT, resultCount(), 0);
    if (!first) {
      SendMessageW(list, LB_SETCURSEL, hitIndex, 0);
      SendMessageW(list, LB_SETTOPINDEX, top, 0);
    }
  }
  if (done)
    --pendingScans;
  if (source->hits.size() >= 5000)
    limited = true;
  if (first && resultCount())
    match(0);
  else
    updateSearch();
  if (visibleHit)
    InvalidateRect(source->pane, nullptr, FALSE);
}
void Viewer::match(int index) {
  if (!finding) {
    find(true);
    return;
  }
  int count = resultCount();
  if (!count)
    return;
  hitIndex = (index % count + count) % count;
  Viewer *source = nullptr;
  auto hit = resultAt(hitIndex, source);
  if (!hit)
    return;
  SendMessageW(list, LB_SETCURSEL, hitIndex, 0);
  updateSearch();
  if (auto peer = desk->partner(source)) {
    peer->destination.reset();
    InvalidateRect(peer->pane, nullptr, FALSE);
    if (desk->collapsed) {
      desk->collapsed = false;
      desk->arrange();
    }
    desk->activate(source, false);
  }
  showPassage(*source, *hit);
}
void Viewer::drawResult(DRAWITEMSTRUCT &d) {
  Viewer *source = nullptr;
  auto hit = resultAt(int(d.itemID), source);
  if (!hit)
    return;
  bool paired = desk->partner(this) != nullptr, both = paired && scope == 2;
  bool selected = d.itemState & ODS_SELECTED;
  auto dc = d.hDC;
  int saved = SaveDC(dc);
  auto bg = selected ? (desk->dark ? RGB(53, 70, 86) : RGB(210, 231, 250)) : desk->side;
  SetDCBrushColor(dc, bg);
  FillRect(dc, &d.rcItem, (HBRUSH)GetStockObject(DC_BRUSH));
  SetBkMode(dc, TRANSPARENT);
  SetTextColor(dc, desk->fg);
  SelectObject(dc, desk->font);
  auto box = d.rcItem;
  InflateRect(&box, -dip(8), -dip(6));
  int height = dip(desk->prefs.size + 6);
  auto label = [&](wstring text) {
    RECT r = box;
    r.bottom = r.top + height;
    DrawTextW(dc, text.c_str(), -1, &r, DT_NOPREFIX | DT_SINGLELINE | DT_END_ELLIPSIS | DT_VCENTER);
    box.top += height;
  };
  auto page = L"Page " + std::to_wstring(hit->page + 1);
  auto name = localName(source->path);
  if (paired) {
    SIZE extent{};
    wstring suffix = both ? L"" : L" \u00b7 " + page;
    auto fits = [&] {
      auto full = name + suffix;
      GetTextExtentPoint32W(dc, full.c_str(), int(full.size()), &extent);
      return extent.cx <= box.right - box.left;
    };
    while (name.size() > 5 && !fits())
      name.replace(name.size() / 2 - 1, 3, L"\u2026");
    label(name + suffix);
  } else
    label(page);
  SetTextColor(dc, desk->dark ? RGB(205, 205, 210) : RGB(60, 65, 72));
  if (both)
    label(page + (desk->index(source) == 0 ? L" \u2022 Left Pane" : L" \u2022 Right Pane"));
  // Fit two preview lines and color only the matched range.
  auto &text = hit->text;
  int begin = 0;
  for (int line = 0; line < 2 && begin < int(text.size()); ++line) {
    SIZE size{};
    int len = 0;
    GetTextExtentExPointW(dc, text.c_str() + begin, int(text.size()) - begin, box.right - box.left,
                          &len, nullptr, &size);
    if (!len)
      break;
    if (line == 0 && hit->matchOffset >= len * 2 - 4) {
      begin = std::max(0, hit->matchOffset - len / 2);
      len = std::min(len, int(text.size()) - begin);
    }
    int end = begin + len;
    if (line == 0 && end < int(text.size())) {
      auto space = text.rfind(L' ', end);
      if (space != wstring::npos && int(space) > begin + len / 2)
        end = int(space) + 1;
    }
    int x = box.left;
    for (int pos = begin; pos < end;) {
      bool marked = pos >= hit->matchOffset && pos < hit->matchOffset + hit->matchLength;
      int next = std::min(end, pos < hit->matchOffset ? hit->matchOffset
                               : marked               ? hit->matchOffset + hit->matchLength
                                                      : end);
      GetTextExtentPoint32W(dc, text.c_str() + pos, next - pos, &size);
      if (marked) {
        SetBkColor(dc, desk->dark ? RGB(118, 94, 79) : RGB(253, 218, 193));
        SetBkMode(dc, OPAQUE);
      }
      ExtTextOutW(dc, x, box.top, ETO_CLIPPED, &box, text.c_str() + pos, next - pos, nullptr);
      SetBkMode(dc, TRANSPARENT);
      x += size.cx;
      pos = next;
    }
    begin = end;
    box.top += size.cy;
  }
  if (d.itemState & ODS_FOCUS)
    DrawFocusRect(dc, &d.rcItem);
  RestoreDC(dc, saved);
}
void Viewer::context(POINT p) {
  if (!pages)
    return;
  if (p.x == -1 && p.y == -1) {
    p = {20, 20};
    ClientToScreen(pane, &p);
  }
  POINT pt = p;
  ScreenToClient(pane, &pt);
  if (image) {
    double x = double(pt.x - surface.left - image->x) / image->displayWidth,
           y = double(pt.y - surface.top) / image->displayHeight;
    annotation = -1;
    for (auto &a : image->annotations)
      if (contains(a.rect, x, y)) {
        annotation = a.index;
        break;
      }
  }
  auto m = CreatePopupMenu();
  for (auto [id, name] :
       std::initializer_list<std::pair<int, const wchar_t *>>{{Undo, L"Undo"},
                                                              {Redo, L"Redo"},
                                                              {Cut, L"Cut"},
                                                              {Copy, L"Copy"},
                                                              {Paste, L"Paste"},
                                                              {DeleteText, L"Delete"},
                                                              {SelectAll, L"Select All"},
                                                              {Deselect, L"Deselect"},
                                                              {CopyPage, L"Copy Page Text"},
                                                              {Highlight, L"Highlight"},
                                                              {Note, L"Add Note\u2026"},
                                                              {SearchSelection, L"Search This PDF"},
                                                              {Browser, L"Search in Browser"}})
    item(m, id, name);
  if (annotation >= 0) {
    item(m, EditNote, L"Edit Note\u2026");
    item(m, DeleteNote, L"Delete Annotation");
  }
  int i = desk->index(this);
  if (i >= 0) {
    item(m, OtherFind, L"Search Other PDF");
    item(m, BothFind, L"Search Both PDFs");
    item(m, LinkStart, L"Link to Other PDF");
    if (image) {
      double x = double(pt.x - surface.left - image->x) / image->displayWidth;
      double y = double(pt.y - surface.top) / image->displayHeight;
      for (int k = 0; k < int(desk->workspace.marks.size()); ++k) {
        auto &mark = desk->workspace.marks[k];
        if (!mark.target)
          continue;
        auto &here = mark.source.id == desk->workspace.ids[i] ? mark.source : *mark.target;
        if (here.passage.page != view.page)
          continue;
        if (std::any_of(here.passage.rects.begin(), here.passage.rects.end(), [&](auto r) {
              return contains(normalized(r, *image, view.rotation), x, y);
            })) {
          AppendMenuW(m, MF_SEPARATOR, 0, nullptr);
          item(m, LinkBase + k, L"Follow Link");
          break;
        }
      }
    }
  }
  AppendMenuW(m, MF_SEPARATOR, 0, nullptr);
  item(m, ClosePDF, L"Close PDF\tCtrl+W");
  desk->menuState(m);
  desk->styleMenu(window, m);
  int id = TrackPopupMenu(m, TPM_RETURNCMD | TPM_RIGHTBUTTON, p.x, p.y, 0, window, nullptr);
  DestroyMenu(m);
  if (id == ClosePDF)
    desk->activate(this);
  if (id)
    desk->command(id);
}
void Viewer::drawOverlays(const Tile &t, float x, float y) {
  ComPtr<ID2D1SolidColorBrush> brush;
  auto rect = [&](BrickRect r, bool active) {
    if (!brush)
      target->CreateSolidColorBrush(D2D1::ColorF(1.f, .76f, .57f), &brush);
    if (!brush)
      return;
    brush->SetOpacity(active ? .48f : .32f);
    auto box = D2D1::RectF(float(x + r.x * t.displayWidth), float(y + r.y * t.displayHeight),
                           float(x + (r.x + r.width) * t.displayWidth),
                           float(y + (r.y + r.height) * t.displayHeight));
    target->FillRectangle(box, brush.Get());
    if (active) {
      brush->SetOpacity(1);
      target->DrawRectangle(box, brush.Get());
    }
  };
  auto show = [&](const Passage &p, bool active) {
    if (p.page == t.page)
      for (auto &r : p.rects)
        rect(normalized(r, t, view.rotation), active);
  };
  for (auto &p : hits)
    if (!destination || p.page != destination->page || p.start != destination->start)
      show(p, false);
  if (destination)
    show(*destination, true);
  show(state.selection, false);
  if (image && image->page == t.page && annotation >= 0)
    for (auto &a : image->annotations)
      if (a.index == annotation)
        rect(a.rect, true);
  int i = desk->index(this);
  if (i >= 0)
    for (auto &m : desk->workspace.marks) {
      bool hot = hotMark >= 0 && hotMark < int(desk->workspace.marks.size()) &&
                 &m == &desk->workspace.marks[hotMark];
      if (m.source.id == desk->workspace.ids[i])
        show(m.source.passage, hot);
      if (m.target && m.target->id == desk->workspace.ids[i])
        show(m.target->passage, hot);
    }
}
void Desk::follow(const Anchor &a) {
  auto v = pair[a.id == workspace.ids[0] ? 0 : 1];
  if (!v)
    return;
  collapsed = false;
  activate(v);
  arrange();
  showPassage(*v, a.passage);
}
