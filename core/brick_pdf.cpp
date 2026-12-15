#include "brick_pdf.h"
#include "fpdf_annot.h"
#include "fpdf_doc.h"
#include "fpdf_formfill.h"
#include "fpdf_save.h"
#include "fpdf_text.h"
#include "fpdfview.h"
#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <map>
#include <mutex>
#include <set>
#include <string>
#include <vector>

namespace {
std::string utf8(const unsigned short *s) {
  std::string out;
  if (!s)
    return out;
  for (size_t i = 0; s[i]; ++i) {
    uint32_t c = s[i];
    if (c >= 0xd800 && c <= 0xdbff && s[i + 1] >= 0xdc00 && s[i + 1] <= 0xdfff)
      c = 0x10000 + ((c - 0xd800) << 10) + (s[++i] - 0xdc00);
    if (c < 0x80)
      out += char(c);
    else if (c < 0x800) {
      out += char(0xc0 | (c >> 6));
      out += char(0x80 | (c & 63));
    } else if (c < 0x10000) {
      out += char(0xe0 | (c >> 12));
      out += char(0x80 | ((c >> 6) & 63));
      out += char(0x80 | (c & 63));
    } else {
      out += char(0xf0 | (c >> 18));
      out += char(0x80 | ((c >> 12) & 63));
      out += char(0x80 | ((c >> 6) & 63));
      out += char(0x80 | (c & 63));
    }
  }
  return out;
}
using Clock = std::chrono::steady_clock;
struct Node {
  std::string title;
  int parent, page;
};
struct Timer {
  int interval;
  TimerCallback callback;
  Clock::time_point next;
};
BrickBuffer bytes(const void *p, size_t n) {
  BrickBuffer b = {};
  if (n) {
    b.data = (unsigned char *)malloc(n);
    if (b.data) {
      memcpy(b.data, p, n);
      b.length = n;
    }
  }
  return b;
}
} // namespace
struct BrickDocument {
  FPDF_FORMFILLINFO info{}; // First member: callbacks can recover their owner.
  IPDF_JSPLATFORM js{};
  FPDF_DOCUMENT pdf = nullptr;
  FPDF_FORMHANDLE form = nullptr;
  FPDF_PAGE page = nullptr;
  int index = -1;
  int rotation = 0;
  bool dirty = false, repaint = false, opening = true;
  BrickHost host{};
  std::vector<Node> outline;
  std::map<int, Timer> timers;
  int nextTimer = 1;
};
namespace {
BrickDocument *owner(FPDF_FORMFILLINFO *info) {
  return reinterpret_cast<BrickDocument *>(info);
}
BrickDocument *jsowner(IPDF_JSPLATFORM *js) {
  return reinterpret_cast<BrickDocument *>(reinterpret_cast<char *>(js) -
                                           offsetof(BrickDocument, js));
}
void invalidate(FPDF_FORMFILLINFO *i, FPDF_PAGE, double, double, double,
                double) {
  owner(i)->repaint = true;
}
void changed(FPDF_FORMFILLINFO *i) {
  auto *d = owner(i);
  if (!d->opening)
    d->dirty = true;
  d->repaint = true;
}
void cursor(FPDF_FORMFILLINFO *, int) {}
void selected(FPDF_FORMFILLINFO *, FPDF_PAGE, double, double, double, double) {}
void textfocus(FPDF_FORMFILLINFO *, FPDF_WIDESTRING, FPDF_DWORD, FPDF_BOOL) {}
void release(FPDF_FORMFILLINFO *) {}
FPDF_PAGE getPage(FPDF_FORMFILLINFO *i, FPDF_DOCUMENT, int index) {
  auto *d = owner(i);
  return index == d->index ? d->page : nullptr;
}
FPDF_PAGE currentPage(FPDF_FORMFILLINFO *i, FPDF_DOCUMENT) {
  return owner(i)->page;
}
int rotation(FPDF_FORMFILLINFO *, FPDF_PAGE) { return 0; }
int setTimer(FPDF_FORMFILLINFO *i, int interval, TimerCallback cb) {
  auto *d = owner(i);
  int id = d->nextTimer++;
  d->timers.emplace(id, Timer{std::max(interval, 10), cb,
                              Clock::now() + std::chrono::milliseconds(
                                                 std::max(interval, 10))});
  return id;
}
void killTimer(FPDF_FORMFILLINFO *i, int id) { owner(i)->timers.erase(id); }
FPDF_SYSTEMTIME localTime(FPDF_FORMFILLINFO *) {
  std::time_t t = std::time(nullptr);
  std::tm v{};
#if defined(_WIN32)
  localtime_s(&v, &t);
#else
  localtime_r(&t, &v);
#endif
  return FPDF_SYSTEMTIME{
      (unsigned short)(v.tm_year + 1900), (unsigned short)(v.tm_mon + 1),
      (unsigned short)v.tm_wday,          (unsigned short)v.tm_mday,
      (unsigned short)v.tm_hour,          (unsigned short)v.tm_min,
      (unsigned short)v.tm_sec,           0};
}
void navigate(FPDF_FORMFILLINFO *i, int page, int, float *, int) {
  auto *d = owner(i);
  if (d->host.navigate)
    d->host.navigate(d->host.context, page);
}
void uri(FPDF_FORMFILLINFO *i, FPDF_BYTESTRING url) {
  auto *d = owner(i);
  if (d->host.uri)
    d->host.uri(d->host.context, url);
}
void named(FPDF_FORMFILLINFO *i, FPDF_BYTESTRING name) {
  auto *d = owner(i);
  int p = d->index;
  if (!strcmp(name, "NextPage"))
    ++p;
  else if (!strcmp(name, "PrevPage"))
    --p;
  else if (!strcmp(name, "FirstPage"))
    p = 0;
  else if (!strcmp(name, "LastPage"))
    p = FPDF_GetPageCount(d->pdf) - 1;
  else
    return;
  if (d->host.navigate)
    d->host.navigate(d->host.context, p);
}
int alert(IPDF_JSPLATFORM *j, FPDF_WIDESTRING message, FPDF_WIDESTRING title,
          int type, int) {
  auto *d = jsowner(j);
  return d->host.alert ? d->host.alert(d->host.context, utf8(message).c_str(),
                                       utf8(title).c_str(), type)
                       : 1;
}
void beep(IPDF_JSPLATFORM *, int) {}
int response(IPDF_JSPLATFORM *, FPDF_WIDESTRING, FPDF_WIDESTRING,
             FPDF_WIDESTRING, FPDF_WIDESTRING, FPDF_BOOL, void *, int) {
  return 0;
}
void walkOutline(BrickDocument *d, FPDF_BOOKMARK parent, int parentIndex,
                 std::set<FPDF_BOOKMARK> &visited, int depth) {
  if (depth > 64)
    return;
  for (auto b = FPDFBookmark_GetFirstChild(d->pdf, parent); b;
       b = FPDFBookmark_GetNextSibling(d->pdf, b)) {
    if (!visited.insert(b).second || d->outline.size() >= 100000)
      return;
    unsigned long n = FPDFBookmark_GetTitle(b, nullptr, 0);
    std::vector<unsigned short> text(n / 2 + 1);
    if (n)
      FPDFBookmark_GetTitle(b, text.data(), n);
    auto dest = FPDFBookmark_GetDest(d->pdf, b);
    if (!dest) {
      auto action = FPDFBookmark_GetAction(b);
      if (action)
        dest = FPDFAction_GetDest(d->pdf, action);
    }
    int index = (int)d->outline.size();
    d->outline.push_back({utf8(text.data()), parentIndex,
                          dest ? FPDFDest_GetDestPageIndex(d->pdf, dest) : -1});
    walkOutline(d, b, index, visited, depth + 1);
  }
}
void closePage(BrickDocument *d) {
  if (!d->page)
    return;
  FORM_ForceToKillFocus(d->form);
  FORM_DoPageAAction(d->page, d->form, FPDFPAGE_AACTION_CLOSE);
  FORM_OnBeforeClosePage(d->page, d->form);
  FPDF_ClosePage(d->page);
  d->page = nullptr;
  d->index = -1;
}
struct Writer {
  FPDF_FILEWRITE file{};
  std::vector<unsigned char> data;
};
int writeBlock(FPDF_FILEWRITE *self, const void *data, unsigned long n) {
  auto *w = reinterpret_cast<Writer *>(self);
  try {
    const auto *p = (const unsigned char *)data;
    w->data.insert(w->data.end(), p, p + n);
    return 1;
  } catch (...) {
    return 0;
  }
}
} // namespace
extern "C" {
void brick_initialize() {
  static std::once_flag flag;
  std::call_once(flag, [] {
    FPDF_LIBRARY_CONFIG config{};
    config.version = 2;
    FPDF_InitLibraryWithConfig(&config);
  });
}
BrickDocument *brick_open(const char *path, const char *password,
                          BrickHost host) {
  brick_initialize();
  auto *d = new BrickDocument;
  d->host = host;
  d->pdf = FPDF_LoadDocument(path, password);
  if (!d->pdf) {
    delete d;
    return nullptr;
  }
  d->info.version = 2;
  d->info.xfa_disabled = 1;
  d->info.Release = release;
  d->info.FFI_Invalidate = invalidate;
  d->info.FFI_OutputSelectedRect = selected;
  d->info.FFI_SetCursor = cursor;
  d->info.FFI_SetTimer = setTimer;
  d->info.FFI_KillTimer = killTimer;
  d->info.FFI_GetLocalTime = localTime;
  d->info.FFI_OnChange = changed;
  d->info.FFI_GetPage = getPage;
  d->info.FFI_GetCurrentPage = currentPage;
  d->info.FFI_GetRotation = rotation;
  d->info.FFI_ExecuteNamedAction = named;
  d->info.FFI_SetTextFieldFocus = textfocus;
  d->info.FFI_DoURIAction = uri;
  d->info.FFI_DoGoToAction = navigate;
  d->js.version = 2;
  d->js.app_alert = alert;
  d->js.app_beep = beep;
  d->js.app_response = response;
  d->info.m_pJsPlatform = &d->js;
  d->form = FPDFDOC_InitFormFillEnvironment(d->pdf, &d->info);
  if (!d->form) {
    FPDF_CloseDocument(d->pdf);
    delete d;
    return nullptr;
  }
  FPDF_SetFormFieldHighlightColor(d->form, FPDF_FORMFIELD_UNKNOWN, 0x00a8d8ff);
  FPDF_SetFormFieldHighlightAlpha(d->form, 30);
  std::set<FPDF_BOOKMARK> visited;
  walkOutline(d, nullptr, -1, visited, 0);
  FORM_DoDocumentJSAction(d->form);
  FORM_DoDocumentOpenAction(d->form);
  d->opening = false;
  return d;
}
unsigned long brick_last_error() { return FPDF_GetLastError(); }
void brick_close(BrickDocument *d) {
  if (!d)
    return;
  closePage(d);
  FORM_DoDocumentAAction(d->form, FPDFDOC_AACTION_WC);
  FPDFDOC_ExitFormFillEnvironment(d->form);
  FPDF_CloseDocument(d->pdf);
  delete d;
}
int brick_page_count(BrickDocument *d) {
  return d ? FPDF_GetPageCount(d->pdf) : 0;
}
BrickSize brick_page_size(BrickDocument *d, int page) {
  FS_SIZEF s{};
  if (d)
    FPDF_GetPageSizeByIndexF(d->pdf, page, &s);
  if (d && d->rotation % 2)
    std::swap(s.width, s.height);
  return {s.width, s.height};
}
int brick_outline_count(BrickDocument *d) {
  return d ? (int)d->outline.size() : 0;
}
BrickOutline brick_outline(BrickDocument *d, int index) {
  if (!d || index < 0 || index >= (int)d->outline.size())
    return {nullptr, -1, -1};
  auto &n = d->outline[index];
  return {n.title.c_str(), n.parent, n.page};
}
int brick_select_page(BrickDocument *d, int index) {
  if (!d || index < 0 || index >= brick_page_count(d))
    return 0;
  if (d->page && index == d->index)
    return 1;
  closePage(d);
  d->index = index;
  d->page = FPDF_LoadPage(d->pdf, index);
  if (!d->page) {
    d->index = -1;
    return 0;
  }
  FORM_OnAfterLoadPage(d->page, d->form);
  FORM_DoPageAAction(d->page, d->form, FPDFPAGE_AACTION_OPEN);
  d->repaint = true;
  return 1;
}
BrickBuffer brick_render(BrickDocument *d, int width, int height) {
  if (!d || !d->page || width <= 0 || height <= 0 || width > 16000 ||
      height > 16000 || (int64_t)width * height > 32000000)
    return {};
  auto bitmap = FPDFBitmap_Create(width, height, 1);
  if (!bitmap)
    return {};
  FPDFBitmap_FillRect(bitmap, 0, 0, width, height, 0xffffffff);
  FPDF_RenderPageBitmap(bitmap, d->page, 0, 0, width, height, d->rotation,
                        FPDF_ANNOT | FPDF_LCD_TEXT);
  FPDF_FFLDraw(d->form, bitmap, d->page, 0, 0, width, height, d->rotation,
               FPDF_ANNOT | FPDF_LCD_TEXT);
  auto out = bytes(FPDFBitmap_GetBuffer(bitmap),
                   (size_t)FPDFBitmap_GetStride(bitmap) * height);
  out.width = width;
  out.height = height;
  out.stride = FPDFBitmap_GetStride(bitmap);
  FPDFBitmap_Destroy(bitmap);
  d->repaint = false;
  return out;
}
void brick_free_buffer(BrickBuffer b) { free(b.data); }
BrickPoint brick_page_point(BrickDocument *d, double x, double y) {
  BrickPoint p{};
  if (d && d->page)
    FPDF_DeviceToPage(d->page, 0, 0, 100000, 100000, d->rotation,
                      (int)(x * 100000), (int)(y * 100000), &p.x, &p.y);
  return p;
}
void brick_set_rotation(BrickDocument *d, int turns) {
  if (d)
    d->rotation = (turns % 4 + 4) % 4;
}
void brick_suspend(BrickDocument *d) {
  if (d)
    closePage(d);
}
BrickRect brick_view_rect(BrickDocument *d, BrickRect r) {
  if (!d || !d->page)
    return {};
  int x0, y0, x1, y1;
  FPDF_PageToDevice(d->page, 0, 0, 100000, 100000, d->rotation, r.x, r.y, &x0,
                    &y0);
  FPDF_PageToDevice(d->page, 0, 0, 100000, 100000, d->rotation, r.x + r.width,
                    r.y + r.height, &x1, &y1);
  return {std::min(x0, x1) / 100000.0, std::min(y0, y1) / 100000.0,
          std::abs(x1 - x0) / 100000.0, std::abs(y1 - y0) / 100000.0};
}
BrickBuffer brick_search_page(BrickDocument *d, int index,
                              const uint16_t *query, int matchCase,
                              int maxHits) {
  if (!d || !query || !query[0] || maxHits <= 0 || index < 0 ||
      index >= brick_page_count(d))
    return {};
  bool temporary = index != d->index || !d->page;
  FPDF_PAGE p = temporary ? FPDF_LoadPage(d->pdf, index) : d->page;
  if (!p)
    return {};
  FPDF_TEXTPAGE text = FPDFText_LoadPage(p);
  std::vector<BrickSearchRect> result;
  if (text) {
    auto search =
        FPDFText_FindStart(text, query, matchCase ? FPDF_MATCHCASE : 0, 0);
    if (search) {
      int count = 0;
      while (count < maxHits && FPDFText_FindNext(search)) {
        ++count;
        int start = FPDFText_GetSchResultIndex(search),
            length = FPDFText_GetSchCount(search);
        BrickSearchRect hit{};
        hit.start = start;
        hit.length = length;
        int first = std::max(0, start - 45);
        auto whitespace = [](unsigned int c) { return c == ' ' || c == '\r' || c == '\n' || c == '\t'; };
        if (first > 0 && !whitespace(FPDFText_GetUnicode(text, first - 1))) {
          while (first < start && !whitespace(FPDFText_GetUnicode(text, first)))
            ++first;
        }
        const int available = std::min(180, FPDFText_CountChars(text) - first);
        hit.context_length = std::max(0, FPDFText_GetText(text, first, available, hit.context) - 1);
        uint16_t prefix[384]{};
        hit.match_offset = std::max(0, FPDFText_GetText(text, first, start - first, prefix) - 1);
        hit.match_length = std::max(0, FPDFText_GetText(
            text, start, std::min(length, available - (start - first)), prefix) - 1);
        int rects = FPDFText_CountRects(text, start, length);
        for (int i = 0; i < rects; ++i) {
          double left, top, right, bottom;
          if (FPDFText_GetRect(text, i, &left, &top, &right, &bottom)) {
            hit.rect = {left, bottom, right - left, top - bottom};
            result.push_back(hit);
          }
        }
      }
      FPDFText_FindClose(search);
    }
    FPDFText_ClosePage(text);
  }
  if (temporary)
    FPDF_ClosePage(p);
  return bytes(result.data(), result.size() * sizeof(BrickSearchRect));
}
int brick_input(BrickDocument *d, int kind, double x, double y, int key,
                int modifiers) {
  if (!d || !d->page)
    return 0;
  switch (kind) {
  case 0:
    return FORM_OnMouseMove(d->form, d->page, modifiers, x, y);
  case 1:
    return FORM_OnLButtonDown(d->form, d->page, modifiers, x, y);
  case 2:
    return FORM_OnLButtonUp(d->form, d->page, modifiers, x, y);
  case 3:
    return FORM_OnKeyDown(d->form, d->page, key, modifiers);
  case 4:
    return FORM_OnKeyUp(d->form, d->page, key, modifiers);
  case 6:
    return FORM_OnLButtonDoubleClick(d->form, d->page, modifiers, x, y);
  case 5:
    return FORM_OnChar(d->form, d->page, key, modifiers);
  default:
    return 0;
  }
}
void brick_replace_selection(BrickDocument *d, const uint16_t *s) {
  if (d && d->page)
    FORM_ReplaceSelection(d->form, d->page, s);
}
BrickBuffer brick_selected_text(BrickDocument *d) {
  if (!d || !d->page)
    return {};
  auto n = FORM_GetSelectedText(d->form, d->page, nullptr, 0);
  std::vector<unsigned short> s(n / 2 + 1);
  if (n)
    FORM_GetSelectedText(d->form, d->page, s.data(), n);
  auto text = utf8(s.data());
  return bytes(text.data(), text.size());
}
int brick_select_all(BrickDocument *d) {
  return d && d->page ? FORM_SelectAllText(d->form, d->page) : 0;
}
int brick_undo(BrickDocument *d) {
  return d && d->page ? FORM_Undo(d->form, d->page) : 0;
}
int brick_redo(BrickDocument *d) {
  return d && d->page ? FORM_Redo(d->form, d->page) : 0;
}
void brick_commit(BrickDocument *d) {
  if (d)
    FORM_ForceToKillFocus(d->form);
}
int brick_dirty(BrickDocument *d) { return d && d->dirty; }
int brick_tick(BrickDocument *d) {
  if (!d)
    return 0;
  auto now = Clock::now();
  std::vector<std::pair<int, TimerCallback>> due;
  for (auto &entry : d->timers) {
    auto &t = entry.second;
    if (t.next <= now) {
      due.emplace_back(entry.first, t.callback);
      t.next = now + std::chrono::milliseconds(t.interval);
    }
  }
  for (auto &entry : due)
    if (d->timers.count(entry.first))
      entry.second(entry.first);
  return d->repaint;
}
int brick_field_type(BrickDocument *d, double x, double y) {
  return d && d->page ? FPDFPage_HasFormFieldAtPoint(d->form, d->page, x, y)
                      : -1;
}
int brick_link_page(BrickDocument *d, double x, double y) {
  if (!d || !d->page)
    return -1;
  auto link = FPDFLink_GetLinkAtPoint(d->page, x, y);
  if (!link)
    return -1;
  auto dest = FPDFLink_GetDest(d->pdf, link);
  if (!dest) {
    auto a = FPDFLink_GetAction(link);
    if (a)
      dest = FPDFAction_GetDest(d->pdf, a);
  }
  return dest ? FPDFDest_GetDestPageIndex(d->pdf, dest) : -1;
}
BrickBuffer brick_link_uri(BrickDocument *d, double x, double y) {
  if (!d || !d->page)
    return {};
  auto link = FPDFLink_GetLinkAtPoint(d->page, x, y);
  auto a = link ? FPDFLink_GetAction(link) : nullptr;
  if (!a || FPDFAction_GetType(a) != PDFACTION_URI)
    return {};
  auto n = FPDFAction_GetURIPath(d->pdf, a, nullptr, 0);
  std::vector<char> s(n + 1);
  FPDFAction_GetURIPath(d->pdf, a, s.data(), n);
  return bytes(s.data(), strlen(s.data()));
}
BrickBuffer brick_save(BrickDocument *d) {
  if (!d)
    return {};
  FORM_ForceToKillFocus(d->form);
  FORM_DoDocumentAAction(d->form, FPDFDOC_AACTION_WS);
  Writer w;
  w.file.version = 1;
  w.file.WriteBlock = writeBlock;
  if (!FPDF_SaveAsCopy(d->pdf, &w.file, FPDF_NO_INCREMENTAL))
    return {};
  return bytes(w.data.data(), w.data.size());
}
void brick_mark_saved(BrickDocument *d) {
  if (d) {
    d->dirty = false;
    FORM_DoDocumentAAction(d->form, FPDFDOC_AACTION_DS);
  }
}
int brick_focus_field(BrickDocument *d, const char *name) {
  if (!d || !d->page)
    return 0;
  for (int i = 0; i < FPDFPage_GetAnnotCount(d->page); ++i) {
    auto a = FPDFPage_GetAnnot(d->page, i);
    if (!a)
      continue;
    auto n = FPDFAnnot_GetFormFieldName(d->form, a, nullptr, 0);
    std::vector<unsigned short> s(n / 2 + 1);
    FPDFAnnot_GetFormFieldName(d->form, a, s.data(), n);
    bool found = utf8(s.data()) == name;
    int result = found ? FORM_SetFocusedAnnot(d->form, a) : 0;
    FPDFPage_CloseAnnot(a);
    if (found)
      return result;
  }
  return 0;
}
BrickBuffer brick_field_value(BrickDocument *d, const char *name) {
  if (!d || !d->page)
    return {};
  for (int i = 0; i < FPDFPage_GetAnnotCount(d->page); ++i) {
    auto a = FPDFPage_GetAnnot(d->page, i);
    if (!a)
      continue;
    auto n = FPDFAnnot_GetFormFieldName(d->form, a, nullptr, 0);
    std::vector<unsigned short> s(n / 2 + 1);
    FPDFAnnot_GetFormFieldName(d->form, a, s.data(), n);
    if (utf8(s.data()) == name) {
      n = FPDFAnnot_GetFormFieldValue(d->form, a, nullptr, 0);
      s.resize(n / 2 + 1);
      FPDFAnnot_GetFormFieldValue(d->form, a, s.data(), n);
      FPDFPage_CloseAnnot(a);
      auto text = utf8(s.data());
      return bytes(text.data(), text.size());
    }
    FPDFPage_CloseAnnot(a);
  }
  return {};
}
}
