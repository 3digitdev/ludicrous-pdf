#include "brick_pdf.h"
#include "fpdf_annot.h"
#include "fpdf_doc.h"
#include "fpdf_formfill.h"
#include "fpdf_fwlevent.h"
#include "fpdf_save.h"
#include "fpdf_text.h"
#include "fpdfview.h"
#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <map>
#include <mutex>
#include <set>
#include <string>
#include <vector>
#if defined(__APPLE__)
#include <malloc/malloc.h>
#elif defined(_WIN32)
#include <windows.h>
#endif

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
  FPDF_TEXTPAGE text = nullptr;
  int index = -1;
  int suspendedIndex = -1;
  int rotation = 0;
  bool dirty = false, repaint = false, opening = true;
  uint64_t revision = 0;
  BrickHost host{};
  std::vector<Node> outline;
  std::map<int, Timer> timers;
  int nextTimer = 1;
  bool translatedBackspace = false;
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
  ++d->revision;
  if (!d->opening)
    d->dirty = true;
  d->repaint = true;
}
void cursor(FPDF_FORMFILLINFO *, int) {}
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
void closePage(BrickDocument *d, bool logical = true) {
  if (!d->page)
    return;
  FORM_ForceToKillFocus(d->form);
  if (logical) FORM_DoPageAAction(d->page, d->form, FPDFPAGE_AACTION_CLOSE);
  FORM_OnBeforeClosePage(d->page, d->form);
  if (d->text) { FPDFText_ClosePage(d->text); d->text = nullptr; }
  FPDF_ClosePage(d->page);
  d->page = nullptr;
  d->index = -1;
}
void resumeForCloseAction(BrickDocument *d) {
  if (d->page || d->suspendedIndex < 0) return;
  d->index = d->suspendedIndex;
  d->suspendedIndex = -1;
  d->page = FPDF_LoadPage(d->pdf, d->index);
  if (d->page) FORM_OnAfterLoadPage(d->page, d->form);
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
  // The pinned PDFium accepts UTF-8 paths on Windows (see windows/save_test.py).
  d->pdf = FPDF_LoadDocument(path, password);
  if (!d->pdf) {
    delete d;
    return nullptr;
  }
  d->info.version = 2;
  d->info.xfa_disabled = 1;
  d->info.Release = release;
  d->info.FFI_Invalidate = invalidate;
  // PDFium draws its own field selection when this optional callback is
  // absent. Providing a no-op opts into host drawing and hides the selection.
  d->info.FFI_OutputSelectedRect = nullptr;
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
  resumeForCloseAction(d);
  closePage(d);
  FORM_DoDocumentAAction(d->form, FPDFDOC_AACTION_WC);
  FPDFDOC_ExitFormFillEnvironment(d->form);
  FPDF_CloseDocument(d->pdf);
  delete d;
#if defined(__APPLE__)
  // Return freed document arenas to the OS on close; keep caches warm during
  // page suspension/quick switching. This does not discard live allocations.
  malloc_zone_pressure_relief(nullptr, 0);
#endif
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
  const bool resume = d->suspendedIndex == index;
  if (!resume) resumeForCloseAction(d);
  closePage(d);
  d->suspendedIndex = -1;
  d->index = index;
  d->page = FPDF_LoadPage(d->pdf, index);
  if (!d->page) {
    d->index = -1;
    return 0;
  }
  FORM_OnAfterLoadPage(d->page, d->form);
  if (!resume) FORM_DoPageAAction(d->page, d->form, FPDFPAGE_AACTION_OPEN);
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
                        FPDF_ANNOT | FPDF_LCD_TEXT | FPDF_RENDER_LIMITEDIMAGECACHE);
  FPDF_FFLDraw(d->form, bitmap, d->page, 0, 0, width, height, d->rotation,
               FPDF_ANNOT | FPDF_LCD_TEXT | FPDF_RENDER_LIMITEDIMAGECACHE);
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
BrickBuffer brick_render_preview(BrickDocument *d, int index, int width, int height) {
  if (!d || index < 0 || index >= brick_page_count(d) || width <= 0 || height <= 0 ||
      width > 16000 || height > 16000 || (int64_t)width * height > 32000000) return {};
  auto page = index == d->index && d->page ? d->page : FPDF_LoadPage(d->pdf, index);
  if (!page) return {};
  const bool temporary = page != d->page;
  if (temporary) FORM_OnAfterLoadPage(page, d->form);
  auto bitmap = FPDFBitmap_Create(width, height, 1);
  BrickBuffer out{};
  if (bitmap) {
    FPDFBitmap_FillRect(bitmap, 0, 0, width, height, 0xffffffff);
    const int flags = FPDF_ANNOT | FPDF_LCD_TEXT | FPDF_RENDER_LIMITEDIMAGECACHE;
    FPDF_RenderPageBitmap(bitmap, page, 0, 0, width, height, d->rotation, flags);
    FPDF_FFLDraw(d->form, bitmap, page, 0, 0, width, height, d->rotation, flags);
    out = bytes(FPDFBitmap_GetBuffer(bitmap), (size_t)FPDFBitmap_GetStride(bitmap) * height);
    out.width = width; out.height = height; out.stride = FPDFBitmap_GetStride(bitmap);
    FPDFBitmap_Destroy(bitmap);
  }
  if (temporary) { FORM_OnBeforeClosePage(page, d->form); FPDF_ClosePage(page); }
  return out;
}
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
  if (d && d->page) {
    d->suspendedIndex = d->index;
    closePage(d, false);
  }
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
static FPDF_TEXTPAGE textPage(BrickDocument *d) {
  if (!d || !d->page) return nullptr;
  if (!d->text) d->text = FPDFText_LoadPage(d->page);
  return d->text;
}
int brick_text_count(BrickDocument *d) {
  auto text = textPage(d);
  return text ? FPDFText_CountChars(text) : 0;
}
BrickTextRange brick_text_word(BrickDocument *d, int index) {
  auto text = textPage(d);
  if (!text || index < 0 || index >= FPDFText_CountChars(text)) return {0, 0};
  auto word = [](unsigned int c) { return c > 127 || (c >= 'a' && c <= 'z') ||
    (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '\''; };
  if (!word(FPDFText_GetUnicode(text, index))) return {index, 1};
  int first = index, end = index + 1, count = FPDFText_CountChars(text);
  while (first > 0 && index - first < 128 && word(FPDFText_GetUnicode(text, first - 1))) --first;
  while (end < count && end - index < 128 && word(FPDFText_GetUnicode(text, end))) ++end;
  return {first, end - first};
}
int brick_text_hit(BrickDocument *d, double x, double y) {
  if (!d || !d->page) return -1;
  auto p = brick_page_point(d, x, y);
  if (brick_field_type(d, p.x, p.y) >= 0) return -2;
  auto text = textPage(d);
  return text ? FPDFText_GetCharIndexAtPos(text, p.x, p.y, 8, 8) : -1;
}
BrickBuffer brick_text_content(BrickDocument *d, int start, int length) {
  auto text = textPage(d);
  if (!text || start < 0 || start >= FPDFText_CountChars(text) || length <= 0) return {};
  length = std::min({length, 32768, FPDFText_CountChars(text) - start});
  std::vector<uint16_t> result(length * 2 + 1);
  FPDFText_GetText(text, start, length, result.data());
  auto value = utf8(result.data());
  return bytes(value.data(), value.size());
}
BrickBuffer brick_text_rects(BrickDocument *d, int start, int length) {
  auto text = textPage(d);
  if (!text || start < 0 || start >= FPDFText_CountChars(text) || length <= 0) return {};
  length = std::min({length, 32768, FPDFText_CountChars(text) - start});
  int count = std::min(512, FPDFText_CountRects(text, start, length));
  std::vector<BrickRect> rects;
  for (int i = 0; i < count; ++i) {
    double left, top, right, bottom;
    if (FPDFText_GetRect(text, i, &left, &top, &right, &bottom))
      rects.push_back({left, bottom, right - left, top - bottom});
  }
  return bytes(rects.data(), rects.size() * sizeof(BrickRect));
}
int brick_add_highlight(BrickDocument *d, const BrickRect *rects, int count,
                        const uint16_t *note, const uint16_t *identifier) {
  return d ? brick_add_highlight_on_page(d, d->index, rects, count, note, identifier) : 0;
}
int brick_add_highlight_on_page(BrickDocument *d, int pageIndex, const BrickRect *rects, int count,
                                const uint16_t *note, const uint16_t *identifier) {
  if (!d || !(FPDF_GetDocPermissions(d->pdf) & 32) || !rects || count <= 0 || count > 512 ||
      pageIndex < 0 || pageIndex >= brick_page_count(d)) return 0;
  const bool temporary = pageIndex != d->index || !d->page;
  auto page = temporary ? FPDF_LoadPage(d->pdf, pageIndex) : d->page;
  if (!page) return 0;
  auto annot = FPDFPage_CreateAnnot(page, FPDF_ANNOT_HIGHLIGHT);
  if (!annot) { if (temporary) FPDF_ClosePage(page); return 0; }
  if (!annot) return 0;
  FPDFAnnot_SetColor(annot, FPDFANNOT_COLORTYPE_Color, 255, 194, 145, 95);
  FPDFAnnot_SetFlags(annot, FPDF_ANNOT_FLAG_PRINT);
  if (note) FPDFAnnot_SetStringValue(annot, "Contents", note);
  if (identifier) FPDFAnnot_SetStringValue(annot, "NM", identifier);
  double left = rects[0].x, bottom = rects[0].y, right = left, top = bottom;
  for (int i = 0; i < count; ++i) {
    const auto &r = rects[i];
    left = std::min(left, r.x); bottom = std::min(bottom, r.y);
    right = std::max(right, r.x + r.width); top = std::max(top, r.y + r.height);
    FS_QUADPOINTSF q{float(r.x), float(r.y + r.height), float(r.x + r.width), float(r.y + r.height),
                    float(r.x), float(r.y), float(r.x + r.width), float(r.y)};
    FPDFAnnot_AppendAttachmentPoints(annot, &q);
  }
  FS_RECTF bounds{float(left), float(top), float(right), float(bottom)};
  FPDFAnnot_SetRect(annot, &bounds);
  FPDFPage_CloseAnnot(annot);
  if (temporary) FPDF_ClosePage(page);
  d->dirty = true; ++d->revision;
  return 1;
}
BrickBuffer brick_annotation_regions(BrickDocument *d) {
  if (!d || !d->page) return {};
  std::vector<BrickAnnotationRegion> result;
  const int count = std::min(4096, FPDFPage_GetAnnotCount(d->page));
  for (int index = 0; index < count && result.size() < 1024; ++index) {
    auto annot = FPDFPage_GetAnnot(d->page, index);
    const auto type = FPDFAnnot_GetSubtype(annot);
    if (type != FPDF_ANNOT_HIGHLIGHT && type != FPDF_ANNOT_TEXT) { FPDFPage_CloseAnnot(annot); continue; }
    BrickAnnotationRegion region{}; region.index = index;
    region.has_note = FPDFAnnot_GetStringValue(annot, "Contents", nullptr, 0) > 2;
    region.editable = (FPDF_GetDocPermissions(d->pdf) & 32) &&
      !(FPDFAnnot_GetFlags(annot) & (FPDF_ANNOT_FLAG_READONLY | FPDF_ANNOT_FLAG_LOCKED | 512));
    auto length = FPDFAnnot_GetStringValue(annot, "NM", nullptr, 0);
    if (length > 0 && length <= 8192) {
      std::vector<uint16_t> name(length / 2 + 1);
      FPDFAnnot_GetStringValue(annot, "NM", name.data(), length);
      auto value = utf8(name.data()); std::strncpy(region.identifier, value.c_str(), sizeof(region.identifier) - 1);
    }
    const size_t quads = std::min<size_t>(512, FPDFAnnot_CountAttachmentPoints(annot));
    if (type == FPDF_ANNOT_HIGHLIGHT && quads > 0) {
      for (size_t q = 0; q < quads && result.size() < 1024; ++q) {
        FS_QUADPOINTSF p{};
        if (!FPDFAnnot_GetAttachmentPoints(annot, q, &p)) continue;
        double left = std::min({p.x1,p.x2,p.x3,p.x4}), right = std::max({p.x1,p.x2,p.x3,p.x4});
        double bottom = std::min({p.y1,p.y2,p.y3,p.y4}), top = std::max({p.y1,p.y2,p.y3,p.y4});
        region.rect = brick_view_rect(d, {left,bottom,right-left,top-bottom}); result.push_back(region);
      }
    } else {
      FS_RECTF r{};
      if (FPDFAnnot_GetRect(annot, &r)) { region.rect = brick_view_rect(d, {r.left,r.bottom,r.right-r.left,r.top-r.bottom}); result.push_back(region); }
    }
    FPDFPage_CloseAnnot(annot);
  }
  return bytes(result.data(), result.size() * sizeof(BrickAnnotationRegion));
}
BrickBuffer brick_annotation_note(BrickDocument *d, int index) {
  if (!d || !d->page || index < 0 || index >= FPDFPage_GetAnnotCount(d->page)) return {nullptr,0,-1,0,0};
  auto annot = FPDFPage_GetAnnot(d->page, index);
  auto length = FPDFAnnot_GetStringValue(annot, "Contents", nullptr, 0);
  std::vector<uint16_t> text(length > 0 && length <= 131074 ? length / 2 + 1 : 1);
  if (length > 0 && length <= 131074) FPDFAnnot_GetStringValue(annot, "Contents", text.data(), length);
  FPDFPage_CloseAnnot(annot);
  if (length > 131074) return {nullptr,0,-1,0,0};
  auto value = utf8(text.data()); return bytes(value.c_str(), value.size());
}
int brick_update_annotation(BrickDocument *d, int index, const uint16_t *note, int remove) {
  if (!d || !d->page || !(FPDF_GetDocPermissions(d->pdf) & 32) || index < 0 || index >= FPDFPage_GetAnnotCount(d->page)) return 0;
  auto annot = FPDFPage_GetAnnot(d->page, index);
  auto type = FPDFAnnot_GetSubtype(annot);
  bool editable = (type == FPDF_ANNOT_HIGHLIGHT || type == FPDF_ANNOT_TEXT) &&
    !(FPDFAnnot_GetFlags(annot) & (FPDF_ANNOT_FLAG_READONLY | FPDF_ANNOT_FLAG_LOCKED | 512));
  int result = editable && !remove && note ? FPDFAnnot_SetStringValue(annot, "Contents", note) : 0;
  FPDFPage_CloseAnnot(annot);
  if (editable && remove) result = FPDFPage_RemoveAnnot(d->page, index);
  if (result) { d->dirty = true; ++d->revision; }
  return result;
}
int brick_edit_annotation(BrickDocument *d, int index, const uint16_t *identifier,
                          const uint16_t *note, int remove) {
  if (!d || !(FPDF_GetDocPermissions(d->pdf) & 32) || index < 0 || index >= brick_page_count(d) || !identifier) return 0;
  bool temporary = index != d->index || !d->page;
  auto page = temporary ? FPDF_LoadPage(d->pdf, index) : d->page;
  if (!page) return 0;
  int result = 0;
  for (int i = 0; i < FPDFPage_GetAnnotCount(page); ++i) {
    auto annot = FPDFPage_GetAnnot(page, i);
    const auto type = FPDFAnnot_GetSubtype(annot);
    if ((type != FPDF_ANNOT_HIGHLIGHT && type != FPDF_ANNOT_TEXT) ||
        (FPDFAnnot_GetFlags(annot) & (FPDF_ANNOT_FLAG_READONLY | FPDF_ANNOT_FLAG_LOCKED | 512))) {
      FPDFPage_CloseAnnot(annot); continue;
    }
    unsigned long count = FPDFAnnot_GetStringValue(annot, "NM", nullptr, 0);
    if (count > 131074) { FPDFPage_CloseAnnot(annot); continue; }
    std::vector<uint16_t> name(count / 2 + 1);
    FPDFAnnot_GetStringValue(annot, "NM", name.data(), count);
    bool matches = utf8(name.data()) == utf8(identifier);
    if (matches && !remove && note) result = FPDFAnnot_SetStringValue(annot, "Contents", note);
    FPDFPage_CloseAnnot(annot);
    if (matches && remove) result = FPDFPage_RemoveAnnot(page, i);
    if (matches) break;
  }
  if (temporary) FPDF_ClosePage(page);
  if (result) { d->dirty = true; ++d->revision; }
  return result;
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
  // Some hosts send only key events; Win32 can also send WM_CHAR for
  // the same Backspace. PDFium edits on the character, exactly once.
  if (kind != 0 && kind != 5) d->translatedBackspace = false;
  switch (kind) {
  case 0:
    return FORM_OnMouseMove(d->form, d->page, modifiers, x, y);
  case 1:
    return FORM_OnLButtonDown(d->form, d->page, modifiers, x, y);
  case 2:
    return FORM_OnLButtonUp(d->form, d->page, modifiers, x, y);
  case 3:
    if (key == FWL_VKEY_A && modifiers == FWL_EVENTFLAG_ControlKey)
      return brick_select_all(d);
    if (key == FWL_VKEY_Back && (brick_edit_state(d).flags & 2)) {
      d->translatedBackspace = true;
      return FORM_OnChar(d->form, d->page, FWL_VKEY_Back, modifiers);
    }
    return FORM_OnKeyDown(d->form, d->page, key, modifiers);
  case 4:
    return FORM_OnKeyUp(d->form, d->page, key, modifiers);
  case 6:
    return FORM_OnLButtonDoubleClick(d->form, d->page, modifiers, x, y);
  case 5:
    if (d->translatedBackspace) {
      d->translatedBackspace = false;
      if (key == FWL_VKEY_Back) return 1;
    }
    return FORM_OnChar(d->form, d->page, key, modifiers);
  default:
    return 0;
  }
}
void brick_replace_selection(BrickDocument *d, const uint16_t *s) {
  if (d && d->page && (brick_edit_state(d).flags & 2))
    FORM_ReplaceSelection(d->form, d->page, s);
}
BrickBuffer brick_selected_text(BrickDocument *d) {
  if (!d || !d->page || !(brick_edit_state(d).flags & 4))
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
BrickEditState brick_edit_state(BrickDocument *d) {
  BrickEditState state{};
  if (!d) return state;
  const auto permissions = FPDF_GetDocPermissions(d->pdf);
  if (permissions & 16) state.flags |= 64;
  if (permissions & 32) state.flags |= 128;
  if (!d->page) return state;
  int pageIndex = -1; FPDF_ANNOTATION annot = nullptr;
  FORM_GetFocusedAnnot(d->form, &pageIndex, &annot);
  if (!annot) return state;
  const int type = FPDFAnnot_GetFormFieldType(d->form, annot);
  const int flags = FPDFAnnot_GetFormFieldFlags(d->form, annot);
  const bool text = pageIndex == d->index && (type == FPDF_FORMFIELD_TEXTFIELD ||
    (type == FPDF_FORMFIELD_COMBOBOX && (flags & FPDF_FORMFLAG_CHOICE_EDIT)));
  if (text) {
    state.flags |= 1;
    const bool editable = !(flags & FPDF_FORMFLAG_READONLY) && (permissions & (32 | 256));
    if (editable) state.flags |= 2;
    if (FORM_GetSelectedText(d->form, d->page, nullptr, 0) > 2) {
      state.flags |= 32;
      if (!(flags & FPDF_FORMFLAG_TEXT_PASSWORD) && (permissions & 16)) state.flags |= 4;
    }
    if (editable && FORM_CanUndo(d->form, d->page)) state.flags |= 8;
    if (editable && FORM_CanRedo(d->form, d->page)) state.flags |= 16;
    FS_RECTF rect{};
    if (FPDFAnnot_GetRect(annot, &rect)) state.focus = brick_view_rect(d, {rect.left,rect.bottom,rect.right-rect.left,rect.top-rect.bottom});
  }
  FPDFPage_CloseAnnot(annot); return state;
}
int brick_focus_text_at(BrickDocument *d, double x, double y) {
  if (!d || !d->page) return 0;
  auto point = brick_page_point(d, x, y);
  const int type = brick_field_type(d, point.x, point.y);
  if (type != FPDF_FORMFIELD_TEXTFIELD && type != FPDF_FORMFIELD_COMBOBOX) return 0;
  FORM_ForceToKillFocus(d->form);
  FORM_OnLButtonDown(d->form, d->page, 0, point.x, point.y);
  FORM_OnLButtonUp(d->form, d->page, 0, point.x, point.y);
  FORM_OnLButtonDoubleClick(d->form, d->page, 0, point.x, point.y);
  FORM_OnLButtonUp(d->form, d->page, 0, point.x, point.y);
  return 1;
}
void brick_commit(BrickDocument *d) {
  if (d)
    FORM_ForceToKillFocus(d->form);
}
int brick_dirty(BrickDocument *d) { return d && d->dirty; }
uint64_t brick_content_revision(BrickDocument *d) { return d ? d->revision : 0; }
int brick_timer_delay(BrickDocument *d) {
  if (!d || d->timers.empty()) return -1;
  auto next = d->timers.begin()->second.next;
  for (const auto &entry : d->timers) next = std::min(next, entry.second.next);
  auto delay = std::chrono::duration_cast<std::chrono::milliseconds>(next - Clock::now()).count();
  return static_cast<int>(std::max<int64_t>(10, std::min<int64_t>(delay, 2147483647)));
}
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
int brick_save_file(BrickDocument *d, const char *path) {
  if (!d || !path) return 0;
  FORM_ForceToKillFocus(d->form);
  FORM_DoDocumentAAction(d->form, FPDFDOC_AACTION_WS);
  struct FileWriter { FPDF_FILEWRITE base; FILE *file; } writer{};
#if defined(_WIN32)
  // The CRT's narrow file APIs use the active code page, unlike PDFium.
  int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, nullptr, 0);
  if (n <= 1) return 0;
  std::wstring destination(n, L'\0');
  if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1,
                           destination.data(), n)) return 0;
  destination.pop_back();
  std::wstring temporary;
  for (int attempt = 0; attempt < 16 && !writer.file; ++attempt) {
    temporary = destination + L"." + std::to_wstring(GetCurrentProcessId()) +
                L"." + std::to_wstring(attempt) + L".tmp";
    if (_wfopen_s(&writer.file, temporary.c_str(), L"wbx") != EEXIST) break;
  }
#else
  writer.file = std::fopen(path, "wb");
#endif
  if (!writer.file) return 0;
  writer.base.version = 1;
  writer.base.WriteBlock = [](FPDF_FILEWRITE *base, const void *data, unsigned long size) -> int {
    auto *self = reinterpret_cast<FileWriter *>(base);
    return std::fwrite(data, 1, size, self->file) == size;
  };
  bool saved = FPDF_SaveAsCopy(d->pdf, &writer.base, FPDF_NO_INCREMENTAL);
  if (std::fclose(writer.file) != 0) saved = false;
#if defined(_WIN32)
  if (saved)
    saved = MoveFileExW(temporary.c_str(), destination.c_str(),
                        MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
  if (!saved) DeleteFileW(temporary.c_str());
#else
  if (!saved) std::remove(path);
#endif
  return saved ? 1 : 0;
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
