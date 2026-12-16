#ifndef BRICK_PDF_H
#define BRICK_PDF_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/* All calls, including destruction, must run on one engine thread. */
typedef struct BrickDocument BrickDocument;
typedef struct {
  double width, height;
} BrickSize;
typedef struct {
  double x, y;
} BrickPoint;
typedef struct {
  double x, y, width, height;
} BrickRect;
typedef struct {
  int start, length;
  BrickRect rect;
  uint16_t context[384];
  int context_length, match_offset, match_length;
} BrickSearchRect;
typedef struct {
  unsigned char *data;
  size_t length;
  int width, height, stride;
} BrickBuffer;
typedef struct {
  const char *title;
  int parent, page;
} BrickOutline;
typedef struct {
  void *context;
  void (*navigate)(void *, int);
  void (*uri)(void *, const char *);
  int (*alert)(void *, const char *, const char *, int);
} BrickHost;
void brick_initialize(void);
BrickDocument *brick_open(const char *path, const char *password,
                          BrickHost host);
unsigned long brick_last_error(void);
void brick_close(BrickDocument *);
int brick_page_count(BrickDocument *);
BrickSize brick_page_size(BrickDocument *, int);
int brick_outline_count(BrickDocument *);
BrickOutline brick_outline(BrickDocument *, int);
int brick_select_page(BrickDocument *, int);
BrickBuffer brick_render(BrickDocument *, int width, int height);
/* Raster a nearby page without navigating, committing focus, or running page actions. */
BrickBuffer brick_render_preview(BrickDocument *, int page, int width, int height);
void brick_set_rotation(BrickDocument *, int quarter_turns);
void brick_suspend(BrickDocument *);
BrickBuffer brick_search_page(BrickDocument *, int page, const uint16_t *query,
                              int match_case, int max_hits);
BrickRect brick_view_rect(BrickDocument *, BrickRect pdf_rect);
/* Text operations use the current page. Results are bounded to 32K characters
   and 512 rectangles; coordinates are unrotated PDF points. */
int brick_text_hit(BrickDocument *, double unit_x, double unit_y);
int brick_text_count(BrickDocument *);
typedef struct { int start, length; } BrickTextRange;
BrickTextRange brick_text_word(BrickDocument *, int index);
BrickBuffer brick_text_content(BrickDocument *, int start, int length);
BrickBuffer brick_text_rects(BrickDocument *, int start, int length);
int brick_add_highlight(BrickDocument *, const BrickRect *, int count,
                        const uint16_t *note, const uint16_t *identifier);
int brick_add_highlight_on_page(BrickDocument *, int page, const BrickRect *, int count,
                                const uint16_t *note, const uint16_t *identifier);
typedef struct { int flags; BrickRect focus; } BrickEditState;
/* focused text=1, editable=2, copyable selection=4, undo=8, redo=16,
   any form selection=32, document copy=64, annotations allowed=128. */
BrickEditState brick_edit_state(BrickDocument *);
int brick_focus_text_at(BrickDocument *, double unit_x, double unit_y);
typedef struct { int index, editable, has_note; char identifier[128]; BrickRect rect; } BrickAnnotationRegion;
BrickBuffer brick_annotation_regions(BrickDocument *);
BrickBuffer brick_annotation_note(BrickDocument *, int index);
int brick_update_annotation(BrickDocument *, int index, const uint16_t *note, int remove);
int brick_save_file(BrickDocument *, const char *path);
int brick_edit_annotation(BrickDocument *, int page, const uint16_t *identifier,
                          const uint16_t *note, int remove);
void brick_free_buffer(BrickBuffer);
/* kind: 0 move, 1 down, 2 up, 3 key down, 4 key up, 5 UTF-16 character. */
BrickPoint brick_page_point(BrickDocument *, double unit_x, double unit_y);
int brick_input(BrickDocument *, int kind, double x, double y, int key,
                int modifiers);
void brick_replace_selection(BrickDocument *, const uint16_t *);
BrickBuffer brick_selected_text(BrickDocument *);
int brick_select_all(BrickDocument *);
int brick_undo(BrickDocument *);
int brick_redo(BrickDocument *);
void brick_commit(BrickDocument *);
int brick_dirty(BrickDocument *);
uint64_t brick_content_revision(BrickDocument *);
int brick_tick(BrickDocument *);
int brick_timer_delay(BrickDocument *); /* milliseconds until next timer; -1 if none */
int brick_field_type(BrickDocument *, double x, double y);
int brick_link_page(BrickDocument *, double x, double y);
BrickBuffer brick_link_uri(BrickDocument *, double x, double y);
BrickBuffer brick_save(BrickDocument *);
void brick_mark_saved(BrickDocument *);
/* Headless validation helpers use the same form controller as the app. */
int brick_focus_field(BrickDocument *, const char *name);
BrickBuffer brick_field_value(BrickDocument *, const char *name);
#ifdef __cplusplus
}
#endif
#endif
