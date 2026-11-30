#ifndef HDIFF_GTK_SNAPSHOT_H
#define HDIFF_GTK_SNAPSHOT_H

#include <stddef.h>
#include <stdint.h>

typedef void (*HDiffSnapshot)(void *snapshot, int width, int height, double scale, void *data);
void *hdiff_snapshot_widget(HDiffSnapshot snapshot, void *data, void (*destroy)(void *));
int hdiff_hdr_texture_available(void);
void *hdiff_hdr_texture(const void *rgba, size_t size, int width, int height);

typedef int (*HDiffKeyHandler)(uint32_t key, uint32_t modifiers, int editing, void *data);
void hdiff_window_on_key(void *window, HDiffKeyHandler handle, void *data, void (*destroy)(void *));

enum {
    HDIFF_CANVAS_MOVE, HDIFF_CANVAS_LEAVE, HDIFF_CANVAS_CLICK, HDIFF_CANVAS_DRAG_BEGIN,
    HDIFF_CANVAS_DRAG, HDIFF_CANVAS_PAN, HDIFF_CANVAS_ZOOM,
};
typedef void (*HDiffCanvasPointer)(int event, double x, double y, int width, int height, double scale, void *data);
void hdiff_canvas_on_pointer(void *widget, HDiffCanvasPointer handle, void *data, void (*destroy)(void *));
double hdiff_widget_display_scale(void *widget);
void hdiff_resize_grip(void *widget, int vertical, void (*resize)(double, void *), void *data, void (*destroy)(void *));
void hdiff_accessible_label(void *widget, const char *name);
void hdiff_text_accessible_label(void *widget, int lane, const char *name);
void hdiff_context_click(void *widget, void (*open)(double, double, void *), void *data, void (*destroy)(void *));
void hdiff_context_menu(void *widget, double x, double y, const char *const *labels, const int *enabled, int count,
                        void (*activate)(int, void *), void *data, void (*destroy)(void *));
void hdiff_modifier_click(void *widget, int double_click, int (*click)(void *), void *data, void (*destroy)(void *));
void hdiff_shelf_drag(void *widget, void (*move)(double, int, void *), void *data, void (*destroy)(void *));

typedef struct {
    int start, end;
} HDiffReportSpan;

typedef struct {
    const char *left;
    const char *right;
    int left_number;
    int right_number;
    int kind;
    int left_offset, left_count;
    int right_offset, right_count;
} HDiffReportRow;

// On error this returns an allocated message owned by the caller.
char *hdiff_text_report(const char *path, void *parent, const char *left, const char *right,
                        const HDiffReportRow *rows, size_t count, const HDiffReportSpan *spans, int numbers, int wrap,
                        const char *paper, int landscape, int font_size);
// Returns 1 when accepted, 0 when cancelled, and -1 when unavailable or rejected.
int hdiff_email_report(const char *path);
char *hdiff_image_profile(const char *path);
void *hdiff_file_thumbnail(const char *path, int size);


typedef struct {
    int32_t anchor;
    int32_t number;
    uint32_t background;
    uint32_t gutter;
    uint32_t flags;
    int32_t source;
    int32_t change;
    uint32_t ribbon;
    uint32_t selected_background;
} HDiffTextLine;

typedef struct {
    int32_t from;
    int32_t to;
    uint32_t color;
    int32_t foreground;
} HDiffTextSpan;

void *hdiff_text_new(int lanes);
void hdiff_text_restyle_row(void *widget, int lane, int row, unsigned int background, unsigned int flags);
void hdiff_text_select_change(void *widget, int change);
void hdiff_text_set_pane(void *widget, int lane, const char *text,
                        const HDiffTextLine *lines, int count, const HDiffTextSpan *spans, int span_count);
void hdiff_text_set_draft(void *widget, int lane, int editing, const char *text);
void hdiff_text_on_draft(void *widget, void (*changed)(const char *, void *), void *data, void (*destroy)(void *));
void hdiff_text_on_context(void *widget, int (*context)(void *, int, int, int, double, double, void *),
                           void *data, void (*destroy)(void *));
void hdiff_text_style(void *widget, const char *family, int font_size, int wrap, int line_spacing,
                     int tab_width, int numbers, uint32_t paper, uint32_t ink, uint32_t muted);
void hdiff_text_reveal(void *widget, int anchor);
void hdiff_text_show_ribbons(void *widget, int enabled);
void hdiff_text_align_blocks(void *widget, int enabled);
int hdiff_text_top_anchor(void *widget);
void hdiff_text_on_layout(void *widget, void (*layout)(const int *, int, int, void *), void *data, void (*destroy)(void *));
void hdiff_window_set_theme(void *window, int dark);
void hdiff_window_set_menubar_hidden(void *window, int hidden);
void hdiff_text_on_anchor(void *widget, int (*select)(int, int, int, void *), void *data, void (*destroy)(void *));
void hdiff_text_on_edit(void *widget, void (*edit)(int, int, int, int, int, void *), void *data, void (*destroy)(void *));
void hdiff_text_editor_enabled(void *widget, int enabled);

char **hdiff_file_applications(const char *path);
int hdiff_launch_file_application(const char *path, const char *identifier);

#endif
