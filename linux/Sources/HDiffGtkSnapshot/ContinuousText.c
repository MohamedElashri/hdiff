#include "HDiffGtkSnapshot.h"
#include <gtk/gtk.h>

typedef struct Surface Surface;
typedef struct {
    int change, first, last;
    uint32_t color;
} Ribbon;
typedef struct {
    Surface *surface;
    GtkTextView *view;
    GtkAdjustment *vertical;
    GtkWidget *gutter;
    GtkWidget *markers;
    GtkWidget *container;
    GtkCssProvider *css;
    HDiffTextLine *lines;
    int count;
    int width;
    GHashTable *spacing;
    int *row_spacing;
    GArray *ribbons;
    int edit_offset;
    int lane;
    gboolean draft;
} Pane;

struct Surface {
    Pane pane[3];
    int count;
    int syncing;
    int numbers;
    uint32_t muted;
    uint32_t paper;
    guint pending_reveal;
    int reveal_anchor;
    int selected_change;
    int (*select)(int, int, int, void *);
    void *selection_data;
    GDestroyNotify destroy_selection;
    GtkWidget *widget;
    GtkWidget *ribbon_layer;
    GtkWidget *paned;
    gboolean align_blocks;
    gboolean needs_alignment;
    int line_spacing;
    guint pending_alignment;
    int measured_rows;
    int *alignment_spacing;
    guint pending_layout;
    int layout_width;
    int layout_starts[3];
    void (*layout)(const int *, int, int, void *);
    void *layout_data;
    GDestroyNotify destroy_layout;
    void (*edit)(int, int, int, int, int, void *);
    void *edit_data;
    GDestroyNotify destroy_edit;
    gboolean editor_enabled;
    void (*draft_changed)(const char *, void *);
    void *draft_data;
    GDestroyNotify destroy_draft;
    int (*context)(void *, int, int, int, double, double, void *);
    void *context_data;
    GDestroyNotify destroy_context;
};

static void schedule_alignment(Surface *surface);

static GdkRGBA color(uint32_t rgb) {
    return (GdkRGBA){((rgb >> 16) & 255) / 255.f, ((rgb >> 8) & 255) / 255.f, (rgb & 255) / 255.f, 1};
}

static int find_anchor(Pane *pane, int anchor) {
    int lo = 0, hi = pane->count;
    while (lo < hi) {
        int middle = lo + (hi - lo) / 2;
        if (pane->lines[middle].anchor < anchor) lo = middle + 1;
        else hi = middle;
    }
    return MIN(lo, pane->count - 1);
}

static void draw_gutter(GtkDrawingArea *area, cairo_t *cr, int width, int height, gpointer data) {
    Pane *pane = data;
    GdkRGBA paper = color(pane->surface->paper);
    gdk_cairo_set_source_rgba(cr, &paper);
    cairo_paint(cr);
    if (!pane->count) return;
    GdkRectangle visible;
    GtkTextIter iter;
    gtk_text_view_get_visible_rect(pane->view, &visible);
    gtk_text_view_get_line_at_y(pane->view, &iter, visible.y, NULL);
    PangoLayout *layout = gtk_widget_create_pango_layout(GTK_WIDGET(pane->view), NULL);
    do {
        int row = gtk_text_iter_get_line(&iter), y, h;
        if (row >= pane->count) break;
        gtk_text_view_get_line_yrange(pane->view, &iter, &y, &h);
        if (y >= visible.y + height) break;
        HDiffTextLine *line = &pane->lines[row];
        GdkRGBA background = color(line->gutter);
        gdk_cairo_set_source_rgba(cr, &background);
        cairo_rectangle(cr, 0, y - visible.y, width, h);
        cairo_fill(cr);
        if (!line->number) continue;
        char number[24];
        g_snprintf(number, sizeof(number), "%d", line->number);
        pango_layout_set_text(layout, number, -1);
        int label_width;
        pango_layout_get_pixel_size(layout, &label_width, NULL);
        GdkRGBA ink = color(pane->surface->muted);
        gdk_cairo_set_source_rgba(cr, &ink);
        cairo_move_to(cr, MAX(2, width - label_width - 6), y - visible.y);
        pango_cairo_show_layout(cr, layout);
    } while (gtk_text_iter_forward_line(&iter));
    g_object_unref(layout);
}

static void draw_markers(GtkDrawingArea *area, cairo_t *cr, int width, int height, gpointer data) {
    Pane *pane = data;
    if (!pane->count) return;
    GdkRectangle visible;
    GtkTextIter iter;
    gtk_text_view_get_visible_rect(pane->view, &visible);
    gtk_text_view_get_line_at_y(pane->view, &iter, visible.y, NULL);
    GdkRGBA muted = color(pane->surface->muted);
    muted.alpha = 0.62;
    gdk_cairo_set_source_rgba(cr, &muted);
    cairo_select_font_face(cr, "monospace", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL);
    cairo_set_font_size(cr, 10);
    do {
        int row = gtk_text_iter_get_line(&iter), y, line_height;
        if (row >= pane->count) break;
        gtk_text_view_get_line_yrange(pane->view, &iter, &y, &line_height);
        if (y >= visible.y + height) break;
        if (!(pane->lines[row].flags & 3)) continue;
        GtkTextIter glyph = iter;
        for (int n = 0; n < 4096; n++, gtk_text_iter_forward_char(&glyph)) {
            gboolean end = gtk_text_iter_ends_line(&glyph) || gtk_text_iter_is_end(&glyph);
            gunichar c = gtk_text_iter_get_char(&glyph);
            const char *mark = end ? ((pane->lines[row].flags & 2) ? "¬" : NULL) :
                (pane->lines[row].flags & 1) ? (c == ' ' ? "·" : c == '\t' ? "→" : NULL) : NULL;
            if (mark) {
                GdkRectangle rect;
                gtk_text_view_get_iter_location(pane->view, &glyph, &rect);
                int x, ypos;
                gtk_text_view_buffer_to_window_coords(pane->view, GTK_TEXT_WINDOW_WIDGET, rect.x, rect.y, &x, &ypos);
                cairo_move_to(cr, x + 1, ypos + rect.height * 0.8);
                cairo_show_text(cr, mark);
            }
            if (end) break;
        }
    } while (gtk_text_iter_forward_line(&iter));
}

static int last_visible_row(Pane *pane, int y) {
    GtkTextIter iter;
    gtk_text_view_get_line_at_y(pane->view, &iter, y, NULL);
    return gtk_text_iter_get_line(&iter);
}

static gboolean ribbon_bounds(Pane *pane, const Ribbon *ribbon, int height, double result[2]) {
    GdkRectangle visible;
    GtkTextIter line;
    int top, bottom, h;
    gtk_text_view_get_visible_rect(pane->view, &visible);
    GtkTextBuffer *buffer = gtk_text_view_get_buffer(pane->view);
    gtk_text_buffer_get_iter_at_line(buffer, &line, ribbon->first);
    gtk_text_view_get_line_yrange(pane->view, &line, &top, NULL);
    gtk_text_buffer_get_iter_at_line(buffer, &line, ribbon->last);
    gtk_text_view_get_line_yrange(pane->view, &line, &bottom, &h);
    result[0] = CLAMP(top - visible.y, -height, 2 * height);
    result[1] = CLAMP(bottom + h - visible.y, -height, 2 * height);
    return result[1] >= 0 && result[0] < height;
}

static guint lower_ribbon(GArray *ribbons, int value, gboolean by_change) {
    guint lo = 0, hi = ribbons->len;
    while (lo < hi) {
        guint middle = lo + (hi - lo) / 2;
        const Ribbon *ribbon = &g_array_index(ribbons, Ribbon, middle);
        int key = by_change ? ribbon->change : ribbon->last;
        if (key < value) lo = middle + 1;
        else hi = middle;
    }
    return lo;
}

static void draw_ribbons(GtkDrawingArea *area, cairo_t *cr, int width, int height, gpointer data) {
    Surface *surface = data;
    Pane *left = &surface->pane[0], *right = &surface->pane[1];
    GtkWidget *a = gtk_paned_get_start_child(GTK_PANED(surface->paned));
    GtkWidget *b = gtk_paned_get_end_child(GTK_PANED(surface->paned));
    graphene_rect_t ab, bb;
    if (!gtk_widget_compute_bounds(a, GTK_WIDGET(area), &ab) ||
        !gtk_widget_compute_bounds(b, GTK_WIDGET(area), &bb)) return;
    double x0 = ab.origin.x + ab.size.width, x1 = bb.origin.x;
    if (x1 <= x0) return;
    GdkRectangle av, bv;
    gtk_text_view_get_visible_rect(left->view, &av);
    gtk_text_view_get_visible_rect(right->view, &bv);
    int first_left = last_visible_row(left, av.y);
    int last_left = last_visible_row(left, av.y + height);
    int first_right = last_visible_row(right, bv.y);
    int last_right = last_visible_row(right, bv.y + height);
    guint start = lower_ribbon(left->ribbons, first_left, FALSE);
    guint peer_start = lower_ribbon(right->ribbons, first_right, FALSE);
    if (peer_start < right->ribbons->len)
        start = MIN(start, lower_ribbon(left->ribbons, g_array_index(right->ribbons, Ribbon, peer_start).change, TRUE));
    for (guint i = start; i < left->ribbons->len; i++) {
        const Ribbon *l = &g_array_index(left->ribbons, Ribbon, i);
        guint peer = lower_ribbon(right->ribbons, l->change, TRUE);
        if (peer >= right->ribbons->len) break;
        const Ribbon *r = &g_array_index(right->ribbons, Ribbon, peer);
        if (l->first > last_left && r->first > last_right) break;
        if (r->change != l->change) continue;
        double y0[2], y1[2];
        gboolean v0 = ribbon_bounds(left, l, height, y0);
        gboolean v1 = ribbon_bounds(right, r, height, y1);
        if (!v0 && !v1 && ((y0[0] < 0) == (y1[0] < 0))) continue;
        double middle = (x0 + x1) / 2;
        GdkRGBA fill = color(l->color);
        fill.alpha = l->change == surface->selected_change ? .90 : .55;
        gdk_cairo_set_source_rgba(cr, &fill);
        cairo_move_to(cr, x0, y0[0]);
        cairo_curve_to(cr, middle, y0[0], middle, y1[0], x1, y1[0]);
        cairo_line_to(cr, x1, y1[1]);
        cairo_curve_to(cr, middle, y1[1], middle, y0[1], x0, y0[1]);
        cairo_close_path(cr);
        cairo_fill(cr);
    }
}

static void scroll_changed(GtkAdjustment *adjustment, gpointer data) {
    Pane *source = data;
    Surface *surface = source->surface;
    gtk_widget_queue_draw(source->gutter);
    gtk_widget_queue_draw(source->markers);
    if (surface->ribbon_layer) gtk_widget_queue_draw(surface->ribbon_layer);
    if (surface->syncing || !source->count || surface->count < 2) return;
    double position = gtk_adjustment_get_value(adjustment);
    GtkTextIter iter;
    int top, h;
    gtk_text_view_get_line_at_y(source->view, &iter, (int)position, &top);
    int row = gtk_text_iter_get_line(&iter);
    if (row >= source->count) return;
    gtk_text_view_get_line_yrange(source->view, &iter, &top, &h);
    double fraction = CLAMP((position - top) / MAX(1, h), 0, 1);
    int anchor = source->lines[row].anchor;
    surface->syncing = 1;
    for (int i = 0; i < surface->count; i++) {
        Pane *other = &surface->pane[i];
        if (other == source || !other->count) continue;
        GtkTextBuffer *buffer = gtk_text_view_get_buffer(other->view);
        gtk_text_buffer_get_iter_at_line(buffer, &iter, find_anchor(other, anchor));
        gtk_text_view_get_line_yrange(other->view, &iter, &top, &h);
        gtk_adjustment_set_value(other->vertical, top + fraction * h);
    }
    surface->syncing = 0;
}

static void copy_original(GtkTextView *view, gpointer data) {
    Pane *pane = data;
    if (pane->draft) return;
    GtkTextIter start, end;
    GtkTextBuffer *buffer = gtk_text_view_get_buffer(view);
    if (!gtk_text_buffer_get_selection_bounds(buffer, &start, &end)) return;
    GString *text = g_string_new(NULL);
    while (gtk_text_iter_compare(&start, &end) < 0) {
        GtkTextIter next = start;
        int line = gtk_text_iter_get_line(&start);
        gboolean crosses = gtk_text_iter_forward_line(&next);
        if (!crosses || gtk_text_iter_compare(&next, &end) > 0) next = end;
        if (line < pane->count && !(pane->lines[line].flags & 4)) {
            GtkTextIter finish = next;
            gboolean newline = gtk_text_iter_get_line(&finish) > line;
            if (newline) gtk_text_iter_backward_char(&finish);
            char *fragment = gtk_text_buffer_get_text(buffer, &start, &finish, FALSE);
            g_string_append(text, fragment);
            g_free(fragment);
            if (newline && (pane->lines[line].flags & 8)) {
                const char *ending = (pane->lines[line].flags & 16) ? "\r\n" :
                                     (pane->lines[line].flags & 32) ? "\r" : "\n";
                g_string_append(text, ending);
            }
        }
        start = next;
    }
    gdk_clipboard_set_text(gtk_widget_get_clipboard(GTK_WIDGET(view)), text->str);
    g_string_free(text, TRUE);
    g_signal_stop_emission_by_name(view, "copy-clipboard");
}

static void free_surface(gpointer data) {
    Surface *surface = data;
    for (int i = 0; i < surface->count; i++) {
        g_hash_table_unref(surface->pane[i].spacing);
        g_array_unref(surface->pane[i].ribbons);
        g_free(surface->pane[i].lines);
        g_free(surface->pane[i].row_spacing);
        g_object_unref(surface->pane[i].css);
    }
    if (surface->destroy_selection) surface->destroy_selection(surface->selection_data);
    if (surface->destroy_edit) surface->destroy_edit(surface->edit_data);
    if (surface->destroy_draft) surface->destroy_draft(surface->draft_data);
    if (surface->destroy_context) surface->destroy_context(surface->context_data);
    if (surface->destroy_layout) surface->destroy_layout(surface->layout_data);
    g_free(surface->alignment_spacing);
    g_free(surface);
}

static void select_gutter(GtkGestureClick *gesture, int presses, double x, double y, gpointer data) {
    Pane *pane = data;
    if (!pane->count || !pane->surface->select || presses != 1) return;
    GtkTextIter iter;
    GdkRectangle visible;
    gtk_text_view_get_visible_rect(pane->view, &visible);
    gtk_text_view_get_line_at_y(pane->view, &iter, visible.y + (int)y, NULL);
    int row = gtk_text_iter_get_line(&iter);
    if (row < pane->count)
        pane->surface->select(pane->lines[row].anchor, FALSE,
            !!(gtk_event_controller_get_current_event_state(GTK_EVENT_CONTROLLER(gesture)) & GDK_ALT_MASK),
            pane->surface->selection_data);
}

static void select_text(GtkGestureClick *gesture, int presses, double x, double y, Pane *pane) {
    Surface *surface = pane->surface;
    if (!pane->count || !surface->select || presses != 1 || pane->draft) return;
    GdkModifierType modifiers = gtk_event_controller_get_current_event_state(GTK_EVENT_CONTROLLER(gesture));
    if (modifiers & (GDK_SHIFT_MASK | GDK_CONTROL_MASK | GDK_SUPER_MASK)) return;
    graphene_point_t view_point = GRAPHENE_POINT_INIT(x, y), gutter_point;
    if (gtk_widget_get_visible(pane->gutter) &&
        gtk_widget_compute_point(GTK_WIDGET(pane->view), pane->gutter, &view_point, &gutter_point) &&
        gtk_widget_contains(pane->gutter, gutter_point.x, gutter_point.y)) return;

    int bx, by, top, height;
    GtkTextIter iter;
    gtk_text_view_window_to_buffer_coords(pane->view, GTK_TEXT_WINDOW_WIDGET, x, y, &bx, &by);
    gtk_text_view_get_line_at_y(pane->view, &iter, by, NULL);
    int row = gtk_text_iter_get_line(&iter);
    gtk_text_view_get_line_yrange(pane->view, &iter, &top, &height);
    if (row < pane->count && by >= top && by < top + height &&
        surface->select(pane->lines[row].anchor, TRUE, !!(modifiers & GDK_ALT_MASK), surface->selection_data))
        gtk_gesture_set_state(GTK_GESTURE(gesture), GTK_EVENT_SEQUENCE_CLAIMED);
}

static gboolean publish_layout(gpointer data) {
    Surface *surface = g_object_get_data(data, "hdiff-surface");
    surface->pending_layout = 0;
    if (!surface->layout || !gtk_widget_get_mapped(surface->widget)) return G_SOURCE_REMOVE;
    int starts[3] = {0};
    int width = gtk_widget_get_width(surface->widget);
    if (width <= 0) return G_SOURCE_REMOVE;
    for (int i = 0; i < surface->count; i++) {
        graphene_rect_t bounds;
        if (!gtk_widget_compute_bounds(surface->pane[i].container, surface->widget, &bounds)
            || bounds.size.width <= 0) return G_SOURCE_REMOVE;
        starts[i] = (int)(bounds.origin.x + .5f);
    }
    if (width != surface->layout_width || memcmp(starts, surface->layout_starts, sizeof(starts)) != 0) {
        surface->layout_width = width;
        memcpy(surface->layout_starts, starts, sizeof(starts));
        surface->layout(starts, surface->count, width, surface->layout_data);
    }
    return G_SOURCE_REMOVE;
}

static void schedule_layout(Surface *surface) {
    if (surface->layout && !surface->pending_layout)
        surface->pending_layout = g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, publish_layout,
                                                 g_object_ref(surface->widget), g_object_unref);
}

static void pane_resized(GtkDrawingArea *area, int width, int height, Pane *pane) {
    schedule_layout(pane->surface);
}

static void viewport_changed(GtkAdjustment *adjustment, gpointer data) {
    schedule_alignment(data);
}

static void surface_mapped(GtkWidget *widget, gpointer data) {
    schedule_alignment(data);
}

static void note_context_position(GtkGestureClick *click, int presses, double x, double y, Pane *pane) {
    GtkTextIter iter;
    int bx, by;
    gtk_text_view_window_to_buffer_coords(pane->view, GTK_TEXT_WINDOW_WIDGET, x, y, &bx, &by);
    gtk_text_view_get_iter_at_location(pane->view, &iter, bx, by);
    pane->edit_offset = gtk_text_iter_get_offset(&iter);
    int row = gtk_text_iter_get_line(&iter);
    Surface *surface = pane->surface;
    if (surface->context && row < pane->count &&
        surface->context(pane->view, pane->lane, pane->lines[row].anchor, pane->lines[row].source,
                         x, y, surface->context_data))
        gtk_gesture_set_state(GTK_GESTURE(click), GTK_EVENT_SEQUENCE_CLAIMED);
}

static void draft_edited(GtkTextBuffer *buffer, Pane *pane) {
    Surface *surface = pane->surface;
    if (!pane->draft || surface->syncing || !surface->draft_changed) return;
    GtkTextIter first, last;
    gtk_text_buffer_get_bounds(buffer, &first, &last);
    g_autofree char *text = gtk_text_buffer_get_text(buffer, &first, &last, TRUE);
    surface->draft_changed(text, surface->draft_data);
}

static int utf16_column(GtkTextIter *position) {
    GtkTextIter line = *position;
    gtk_text_iter_set_line_offset(&line, 0);
    char *prefix = gtk_text_iter_get_slice(&line, position);
    glong length = 0;
    gunichar2 *utf16 = g_utf8_to_utf16(prefix, -1, NULL, &length, NULL);
    g_free(utf16);
    g_free(prefix);
    return (int)length + 1;
}

static void edit_context(GSimpleAction *action, GVariant *argument, Pane *pane) {
    Surface *surface = pane->surface;
    if (!surface->edit || !surface->editor_enabled) return;
    GtkTextBuffer *buffer = gtk_text_view_get_buffer(pane->view);
    GtkTextIter clicked, start, end;
    if (pane->edit_offset < 0) {
        gtk_text_buffer_get_iter_at_mark(buffer, &clicked, gtk_text_buffer_get_insert(buffer));
    } else {
        gtk_text_buffer_get_iter_at_offset(buffer, &clicked, pane->edit_offset);
    }
    int last_line = 0, last_column = 0;
    if (gtk_text_buffer_get_selection_bounds(buffer, &start, &end) &&
        gtk_text_iter_compare(&clicked, &start) >= 0 && gtk_text_iter_compare(&clicked, &end) <= 0) {
        int start_row = gtk_text_iter_get_line(&start);
        int end_row = gtk_text_iter_get_line(&end);
        if (start_row < pane->count && end_row < pane->count &&
            pane->lines[start_row].source == pane->lines[end_row].source && pane->lines[end_row].number > 0) {
            clicked = start;
            last_line = pane->lines[end_row].number;
            last_column = utf16_column(&end);
        }
    }
    int row = gtk_text_iter_get_line(&clicked);
    if (row >= pane->count || pane->lines[row].number <= 0 || pane->lines[row].source < 0) return;
    surface->edit(pane->lines[row].source, pane->lines[row].number, utf16_column(&clicked),
                  last_line, last_column, surface->edit_data);
}

static void split_allocated(GObject *paned, GParamSpec *property, gpointer data) {
    int minimum = 0, maximum = 0;
    g_object_get(paned, "min-position", &minimum, "max-position", &maximum, NULL);
    if (maximum <= 0 || g_object_get_data(paned, "hdiff-position-set")) return;
    g_object_set_data(paned, "hdiff-position-set", GINT_TO_POINTER(1));
    int width = gtk_widget_get_width(GTK_WIDGET(paned)) - 5;
    int target = (width > 0 ? width : minimum + maximum) / GPOINTER_TO_INT(data);
    gtk_paned_set_position(GTK_PANED(paned), CLAMP(target, minimum, maximum));
}

static GtkWidget *split_panes(GtkWidget *left, GtkWidget *right, int count) {
    GtkWidget *widget = gtk_paned_new(GTK_ORIENTATION_HORIZONTAL);
    GtkPaned *paned = GTK_PANED(widget);
    gtk_paned_set_start_child(paned, left);
    gtk_paned_set_end_child(paned, right);
    gtk_paned_set_resize_start_child(paned, TRUE);
    gtk_paned_set_resize_end_child(paned, TRUE);
    gtk_paned_set_shrink_start_child(paned, FALSE);
    gtk_paned_set_shrink_end_child(paned, FALSE);
    gtk_paned_set_wide_handle(paned, TRUE);
    g_signal_connect(paned, "notify::max-position", G_CALLBACK(split_allocated), GINT_TO_POINTER(count));
    return widget;
}

void *hdiff_text_new(int lanes) {
    GtkWidget *box = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
    Surface *surface = g_new0(Surface, 1);
    surface->widget = box;
    surface->count = CLAMP(lanes, 1, 3);
    surface->selected_change = -1;
    GtkWidget *panes[3];
    g_object_set_data_full(G_OBJECT(box), "hdiff-surface", surface, free_surface);
    g_signal_connect(box, "map", G_CALLBACK(surface_mapped), surface);
    for (int i = 0; i < surface->count; i++) {
        Pane *pane = &surface->pane[i];
        pane->surface = surface;
        pane->lane = i;
        pane->ribbons = g_array_new(FALSE, FALSE, sizeof(Ribbon));
        pane->spacing = g_hash_table_new(g_direct_hash, g_direct_equal);
        GtkWidget *scroll = gtk_scrolled_window_new();
        GtkWidget *view = gtk_text_view_new();
        pane->view = GTK_TEXT_VIEW(view);
        g_signal_connect(gtk_text_view_get_buffer(pane->view), "changed", G_CALLBACK(draft_edited), pane);
        pane->edit_offset = -1;
        gtk_text_view_set_editable(pane->view, FALSE);
        gtk_text_view_set_left_margin(pane->view, 7);
        gtk_text_view_set_right_margin(pane->view, 10);
        gtk_widget_set_hexpand(scroll, TRUE);
        gtk_widget_set_vexpand(scroll, TRUE);
        gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(scroll), view);
        GtkWidget *overlay = gtk_overlay_new();
        gtk_overlay_set_child(GTK_OVERLAY(overlay), scroll);
        pane->container = overlay;
        pane->markers = gtk_drawing_area_new();
        g_signal_connect(pane->markers, "resize", G_CALLBACK(pane_resized), pane);
        gtk_widget_set_can_target(pane->markers, FALSE);
        gtk_overlay_add_overlay(GTK_OVERLAY(overlay), pane->markers);
        gtk_drawing_area_set_draw_func(GTK_DRAWING_AREA(pane->markers), draw_markers, pane, NULL);
        gtk_widget_set_size_request(overlay, surface->count > 1 ? 96 : -1, -1);
        panes[i] = overlay;
        pane->gutter = gtk_drawing_area_new();
        gtk_drawing_area_set_draw_func(GTK_DRAWING_AREA(pane->gutter), draw_gutter, pane, NULL);
        gtk_text_view_set_gutter(pane->view, GTK_TEXT_WINDOW_LEFT, pane->gutter);
        GtkGesture *click = gtk_gesture_click_new();
        gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(click), GDK_BUTTON_PRIMARY);
        g_signal_connect(click, "released", G_CALLBACK(select_gutter), pane);
        gtk_widget_add_controller(pane->gutter, GTK_EVENT_CONTROLLER(click));
        GtkGesture *primary = gtk_gesture_click_new();
        gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(primary), GDK_BUTTON_PRIMARY);
        gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(primary), GTK_PHASE_CAPTURE);
        g_signal_connect(primary, "pressed", G_CALLBACK(select_text), pane);
        gtk_widget_add_controller(view, GTK_EVENT_CONTROLLER(primary));
        GtkGesture *right = gtk_gesture_click_new();
        gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(right), GDK_BUTTON_SECONDARY);
        gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(right), GTK_PHASE_CAPTURE);
        g_signal_connect(right, "pressed", G_CALLBACK(note_context_position), pane);
        gtk_widget_add_controller(view, GTK_EVENT_CONTROLLER(right));
        GSimpleActionGroup *editor = g_simple_action_group_new();
        GSimpleAction *action = g_simple_action_new("open", NULL);
        g_signal_connect(action, "activate", G_CALLBACK(edit_context), pane);
        g_action_map_add_action(G_ACTION_MAP(editor), G_ACTION(action));
        g_object_unref(action);
        gtk_widget_insert_action_group(view, "hdiff-editor", G_ACTION_GROUP(editor));
        g_object_unref(editor);
        pane->vertical = gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(scroll));
        g_signal_connect(pane->vertical, "value-changed", G_CALLBACK(scroll_changed), pane);
        g_signal_connect(gtk_scrolled_window_get_hadjustment(GTK_SCROLLED_WINDOW(scroll)), "changed",
                         G_CALLBACK(viewport_changed), surface);
        g_signal_connect(view, "copy-clipboard", G_CALLBACK(copy_original), pane);
        pane->css = gtk_css_provider_new();
        gtk_style_context_add_provider(gtk_widget_get_style_context(view), GTK_STYLE_PROVIDER(pane->css),
                                       GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    }
    GtkWidget *container = panes[surface->count - 1];
    for (int i = surface->count - 2; i >= 0; i--)
        container = split_panes(panes[i], container, surface->count - i);
    gtk_widget_set_hexpand(container, TRUE);
    gtk_widget_set_vexpand(container, TRUE);
    if (surface->count == 2) {
        surface->paned = container;
        GtkWidget *overlay = gtk_overlay_new();
        gtk_widget_set_hexpand(overlay, TRUE);
        gtk_widget_set_vexpand(overlay, TRUE);
        gtk_overlay_set_child(GTK_OVERLAY(overlay), container);
        surface->ribbon_layer = gtk_drawing_area_new();
        gtk_widget_set_can_target(surface->ribbon_layer, FALSE);
        gtk_drawing_area_set_draw_func(GTK_DRAWING_AREA(surface->ribbon_layer), draw_ribbons, surface, NULL);
        gtk_overlay_add_overlay(GTK_OVERLAY(overlay), surface->ribbon_layer);
        gtk_widget_set_visible(surface->ribbon_layer, FALSE);
        container = overlay;
    }
    gtk_box_append(GTK_BOX(box), container);
    return box;
}

static int text_width(Pane *pane) {
    GdkRectangle rect;
    gtk_text_view_get_visible_rect(pane->view, &rect);
    return rect.width - gtk_text_view_get_left_margin(pane->view) - gtk_text_view_get_right_margin(pane->view);
}

static gboolean finish_alignment(Surface *surface) {
    g_clear_pointer(&surface->alignment_spacing, g_free);
    surface->pending_alignment = 0;
    return G_SOURCE_REMOVE;
}

static gboolean measure_alignment(Surface *surface, GtkTextBuffer **buffers, int rows) {
    GtkTextIter starts[3];
    for (int i = 0; i < surface->count; i++)
        gtk_text_buffer_get_iter_at_line(buffers[i], &starts[i], surface->measured_rows);

    // Character rectangles exclude below-line padding, so existing alignment can
    // stay in place while GTK measures a new pass between input and redraws.
    gint64 deadline = g_get_monotonic_time() + 8000;
    do {
        int row = surface->measured_rows++;
        int height[3], tallest = 0;
        for (int i = 0; i < surface->count; i++) {
            GtkTextIter end = starts[i];
            if (!gtk_text_iter_ends_line(&end)) gtk_text_iter_forward_to_line_end(&end);
            GtkTextView *view = surface->pane[i].view;
            GdkRectangle first, last;
            gtk_text_view_get_iter_location(view, &starts[i], &first);
            gtk_text_view_get_iter_location(view, &end, &last);
            height[i] = last.y - first.y + last.height;
            tallest = MAX(tallest, height[i]);
            gtk_text_iter_forward_line(&starts[i]);
        }
        for (int i = 0; i < surface->count; i++)
            surface->alignment_spacing[(size_t)i * rows + row] = height[i] < tallest
                ? tallest - height[i] + surface->line_spacing : 0;
    } while (surface->measured_rows < rows && g_get_monotonic_time() < deadline);
    return surface->measured_rows == rows;
}

static gboolean align_after_layout(gpointer data) {
    Surface *surface = g_object_get_data(data, "hdiff-surface");
    if (!gtk_widget_get_mapped(surface->widget)) {
        surface->needs_alignment |= surface->alignment_spacing != NULL;
        return finish_alignment(surface);
    }
    gboolean enabled = surface->align_blocks && surface->count > 1;
    gboolean changed = surface->needs_alignment;
    int rows = surface->pane[0].count;
    for (int i = 0; i < surface->count; i++) {
        Pane *pane = &surface->pane[i];
        int width = text_width(pane);
        if (surface->align_blocks && width <= 0) {
            surface->needs_alignment = TRUE;
            return finish_alignment(surface);
        }
        changed |= width != pane->width;
        pane->width = width;
        enabled &= pane->count == rows;
    }
    if (!changed && !surface->alignment_spacing) return finish_alignment(surface);
    if (changed) g_clear_pointer(&surface->alignment_spacing, g_free);
    surface->needs_alignment = FALSE;
    if (!enabled) {
        surface->syncing = 1;
        for (int i = 0; i < surface->count; i++) {
            Pane *pane = &surface->pane[i];
            if (!pane->row_spacing) continue;
            GtkTextBuffer *buffer = gtk_text_view_get_buffer(pane->view);
            GtkTextIter start, end;
            gtk_text_buffer_get_bounds(buffer, &start, &end);
            GHashTableIter tags;
            gpointer tag;
            g_hash_table_iter_init(&tags, pane->spacing);
            while (g_hash_table_iter_next(&tags, NULL, &tag))
                gtk_text_buffer_remove_tag(buffer, tag, &start, &end);
            g_clear_pointer(&pane->row_spacing, g_free);
        }
    } else if (rows > 0) {
        GtkTextBuffer *buffers[3];
        for (int i = 0; i < surface->count; i++) buffers[i] = gtk_text_view_get_buffer(surface->pane[i].view);
        if (!surface->alignment_spacing) {
            surface->alignment_spacing = g_new(int, (size_t)rows * surface->count);
            surface->measured_rows = 0;
        }
        surface->syncing = 1;
        if (!measure_alignment(surface, buffers, rows)) {
            surface->syncing = 0;
            return G_SOURCE_CONTINUE;
        }
        for (int i = 0; i < surface->count; i++) {
            Pane *pane = &surface->pane[i];
            if (!pane->row_spacing) pane->row_spacing = g_new0(int, rows);
            const int *spacing = surface->alignment_spacing + (size_t)i * rows;
            for (int row = 0; row < rows;) {
                int previous = pane->row_spacing[row], pixels = spacing[row], next = row + 1;
                if (previous == pixels) {
                    row = next;
                    continue;
                }
                while (next < rows && pane->row_spacing[next] == previous && spacing[next] == pixels) next++;
                GtkTextIter start, end;
                gtk_text_buffer_get_iter_at_line(buffers[i], &start, row);
                gtk_text_buffer_get_iter_at_line(buffers[i], &end, next);
                if (previous) {
                    GtkTextTag *tag = g_hash_table_lookup(pane->spacing, GINT_TO_POINTER(previous));
                    gtk_text_buffer_remove_tag(buffers[i], tag, &start, &end);
                }
                if (pixels) {
                    GtkTextTag *tag = g_hash_table_lookup(pane->spacing, GINT_TO_POINTER(pixels));
                    if (!tag) {
                        tag = gtk_text_buffer_create_tag(buffers[i], NULL, "pixels-below-lines", pixels, NULL);
                        g_hash_table_insert(pane->spacing, GINT_TO_POINTER(pixels), tag);
                    }
                    gtk_text_buffer_apply_tag(buffers[i], tag, &start, &end);
                }
                for (; row < next; row++) pane->row_spacing[row] = pixels;
            }
        }
    }
    surface->syncing = 0;
    for (int i = 0; i < surface->count; i++) gtk_widget_queue_draw(surface->pane[i].gutter);
    if (surface->ribbon_layer) gtk_widget_queue_draw(surface->ribbon_layer);
    return finish_alignment(surface);
}

static gboolean begin_alignment(gpointer data) {
    Surface *surface = g_object_get_data(data, "hdiff-surface");
    surface->pending_alignment = g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, align_after_layout,
                                                 g_object_ref(surface->widget), g_object_unref);
    return G_SOURCE_REMOVE;
}

static void schedule_alignment(Surface *surface) {
    if (!surface->align_blocks && !surface->needs_alignment) return;
    if (!surface->pending_alignment)
        surface->pending_alignment = g_timeout_add_full(G_PRIORITY_DEFAULT_IDLE, 60, begin_alignment,
                                                       g_object_ref(surface->widget), g_object_unref);
}

void hdiff_text_show_ribbons(void *widget, int enabled) {
    Surface *surface = g_object_get_data(widget, "hdiff-surface");
    if (!surface->ribbon_layer || !!enabled == gtk_widget_get_visible(surface->ribbon_layer)) return;
    GdkDisplay *display = gtk_widget_get_display(surface->widget);
    if (enabled) {
        if (!g_object_get_data(G_OBJECT(display), "hdiff-ribbon-style")) {
            GtkCssProvider *css = gtk_css_provider_new();
            gtk_css_provider_load_from_string(css, ".hdiff-ribbon-divider > separator { min-width: 24px; }");
            gtk_style_context_add_provider_for_display(display, GTK_STYLE_PROVIDER(css), GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
            g_object_set_data_full(G_OBJECT(display), "hdiff-ribbon-style", css, g_object_unref);
        }
        gtk_widget_add_css_class(surface->paned, "hdiff-ribbon-divider");
    } else {
        gtk_widget_remove_css_class(surface->paned, "hdiff-ribbon-divider");
    }
    gtk_widget_set_visible(surface->ribbon_layer, enabled);
}

void hdiff_text_align_blocks(void *widget, int enabled) {
    Surface *surface = g_object_get_data(widget, "hdiff-surface");
    if (surface->align_blocks == !!enabled) return;
    surface->align_blocks = !!enabled;
    surface->needs_alignment = TRUE;
    schedule_alignment(surface);
}

void hdiff_text_on_edit(void *widget, void (*edit)(int, int, int, int, int, void *), void *data, void (*destroy)(void *)) {
    Surface *surface = g_object_get_data(widget, "hdiff-surface");
    if (surface->destroy_edit) surface->destroy_edit(surface->edit_data);
    surface->edit = edit;
    surface->edit_data = data;
    surface->destroy_edit = destroy;
}

void hdiff_text_editor_enabled(void *widget, int enabled) {
    Surface *surface = g_object_get_data(widget, "hdiff-surface");
    if (!!enabled == surface->editor_enabled) return;
    surface->editor_enabled = !!enabled;
    GMenu *menu = enabled ? g_menu_new() : NULL;
    if (menu) g_menu_append(menu, "Open Source in Editor", "hdiff-editor.open");
    for (int i = 0; i < surface->count; i++)
        gtk_text_view_set_extra_menu(surface->pane[i].view, menu ? G_MENU_MODEL(menu) : NULL);
    if (menu) g_object_unref(menu);
}

static void apply_color(GtkTextBuffer *buffer, const GtkTextIter *start, const GtkTextIter *end, uint32_t rgb, int kind) {
    if (gtk_text_iter_compare(start, end) >= 0) return;
    char key[24];
    g_snprintf(key, sizeof(key), "%d-%06x", kind, rgb);
    GtkTextTag *tag = gtk_text_tag_table_lookup(gtk_text_buffer_get_tag_table(buffer), key);
    if (!tag) {
        GdkRGBA value = color(rgb);
        const char *property = kind == 0 ? "paragraph-background-rgba" :
                               kind == 1 ? "background-rgba" : "foreground-rgba";
        tag = gtk_text_buffer_create_tag(buffer, key, property, &value, NULL);
        g_object_set_data(G_OBJECT(tag), "hdiff-color-tag", GINT_TO_POINTER(1));
    }
    gtk_text_buffer_apply_tag(buffer, tag, start, end);
}

static void remove_color_tag(GtkTextTag *tag, gpointer data) {
    if (!g_object_get_data(G_OBJECT(tag), "hdiff-color-tag")) return;
    GtkTextBuffer *buffer = data;
    GtkTextIter start, end;
    gtk_text_buffer_get_bounds(buffer, &start, &end);
    gtk_text_buffer_remove_tag(buffer, tag, &start, &end);
}

void hdiff_text_on_draft(void *widget, void (*changed)(const char *, void *), void *data, void (*destroy)(void *)) {
    Surface *surface = g_object_get_data(widget, "hdiff-surface");
    surface->draft_changed = changed;
    surface->draft_data = data;
    surface->destroy_draft = destroy;
}

void hdiff_text_on_context(void *widget, int (*context)(void *, int, int, int, double, double, void *),
                           void *data, void (*destroy)(void *)) {
    Surface *surface = g_object_get_data(widget, "hdiff-surface");
    surface->context = context;
    surface->context_data = data;
    surface->destroy_context = destroy;
}

void hdiff_text_accessible_label(void *widget, int lane, const char *name) {
    Surface *surface = g_object_get_data(widget, "hdiff-surface");
    hdiff_accessible_label(surface->pane[lane].view, name);
}

void hdiff_text_set_draft(void *widget, int lane, int editing, const char *text) {
    Surface *surface = g_object_get_data(widget, "hdiff-surface");
    Pane *pane = &surface->pane[lane];
    gboolean newly_editing = !gtk_text_view_get_editable(pane->view) && editing;
    pane->draft = text != NULL;
    gtk_text_view_set_editable(pane->view, editing && pane->draft);
    GtkTextBuffer *buffer = gtk_text_view_get_buffer(pane->view);
    gtk_text_buffer_set_enable_undo(buffer, pane->draft);
    if (newly_editing && gtk_widget_get_mapped(GTK_WIDGET(pane->view)))
        gtk_widget_grab_focus(GTK_WIDGET(pane->view));
}

static void recolor_rows(Pane *pane, int first, int end_row, uint32_t previous, uint32_t next) {
    if (previous == next) return;
    GtkTextBuffer *buffer = gtk_text_view_get_buffer(pane->view);
    GtkTextIter start, end;
    if (!gtk_text_buffer_get_iter_at_line(buffer, &start, first)) return;
    if (!gtk_text_buffer_get_iter_at_line(buffer, &end, end_row)) gtk_text_buffer_get_end_iter(buffer, &end);
    char key[24];
    g_snprintf(key, sizeof(key), "0-%06x", previous);
    GtkTextTag *old = gtk_text_tag_table_lookup(gtk_text_buffer_get_tag_table(buffer), key);
    if (old) gtk_text_buffer_remove_tag(buffer, old, &start, &end);
    apply_color(buffer, &start, &end, next, 0);
}

void hdiff_text_restyle_row(void *widget, int lane, int row, uint32_t background, uint32_t flags) {
    Surface *surface = g_object_get_data(widget, "hdiff-surface");
    Pane *pane = &surface->pane[lane];
    if (row >= pane->count) return;
    HDiffTextLine *line = &pane->lines[row];
    recolor_rows(pane, row, row + 1, line->background, background);
    line->background = background;
    line->flags = flags;
}

static void color_change(Pane *pane, int change, gboolean selected) {
    if (change < 0) return;
    guint index = lower_ribbon(pane->ribbons, change, TRUE);
    if (index == pane->ribbons->len) return;
    const Ribbon *ribbon = &g_array_index(pane->ribbons, Ribbon, index);
    if (ribbon->change != change) return;

    // Unified rows can use both deletion and addition colors in the same change.
    for (int row = ribbon->first; row <= ribbon->last;) {
        uint32_t base = pane->lines[row].background, highlight = pane->lines[row].selected_background;
        int next = row + 1;
        while (next <= ribbon->last && pane->lines[next].background == base &&
               pane->lines[next].selected_background == highlight) next++;
        recolor_rows(pane, row, next, selected ? base : highlight, selected ? highlight : base);
        row = next;
    }
}

void hdiff_text_select_change(void *widget, int change) {
    Surface *surface = g_object_get_data(widget, "hdiff-surface");
    if (surface->selected_change == change) return;
    for (int i = 0; i < surface->count; i++) {
        color_change(&surface->pane[i], surface->selected_change, FALSE);
        color_change(&surface->pane[i], change, TRUE);
    }
    surface->selected_change = change;
    if (surface->ribbon_layer) gtk_widget_queue_draw(surface->ribbon_layer);
}

void hdiff_text_set_pane(void *widget, int lane, const char *text,
                        const HDiffTextLine *lines, int count, const HDiffTextSpan *spans, int span_count) {
    Surface *surface = g_object_get_data(widget, "hdiff-surface");
    if (!surface || lane >= surface->count) return;
    Pane *pane = &surface->pane[lane];
    gboolean same_count = pane->count == count;
    g_free(pane->lines);
    pane->lines = count ? g_memdup2(lines, sizeof(*lines) * count) : NULL;
    pane->count = count;
    g_array_set_size(pane->ribbons, 0);
    for (int row = 0; row < count;) {
        const HDiffTextLine *line = &lines[row];
        int end = row + 1;
        if (line->change >= 0) {
            while (end < count && lines[end].change == line->change) end++;
            Ribbon ribbon = {line->change, row, end - 1, line->ribbon};
            g_array_append_val(pane->ribbons, ribbon);
        }
        row = end;
    }
    if (surface->ribbon_layer) gtk_widget_queue_draw(surface->ribbon_layer);
    GtkTextBuffer *buffer = gtk_text_view_get_buffer(pane->view);
    GtkTextIter first, last;
    gtk_text_buffer_get_bounds(buffer, &first, &last);
    g_autofree char *previous = gtk_text_buffer_get_text(buffer, &first, &last, TRUE);
    gboolean same_text = strcmp(previous, text) == 0;
    gboolean keep_spacing = same_text && same_count && !pane->draft;
    surface->syncing = 1;
    if (keep_spacing) {
        // Search and syntax only change paint. Preserve paragraph padding.
        gtk_text_tag_table_foreach(gtk_text_buffer_get_tag_table(buffer), remove_color_tag, buffer);
    } else if (same_text) {
        gtk_text_buffer_remove_all_tags(buffer, &first, &last);
    } else {
        if (pane->draft) gtk_text_buffer_begin_irreversible_action(buffer);
        gtk_text_buffer_set_text(buffer, text, -1);
        if (pane->draft) gtk_text_buffer_end_irreversible_action(buffer);
    }
    if (!keep_spacing) g_clear_pointer(&pane->row_spacing, g_free);
    // One tag per run avoids repeatedly invalidating the text view's layout
    // for consecutive rows that share a background.
    for (int row = 0; row < count;) {
        uint32_t background = lines[row].background;
        int next = row + 1;
        while (next < count && lines[next].background == background) next++;
        GtkTextIter start, end;
        if (!gtk_text_buffer_get_iter_at_line(buffer, &start, row)) break;
        if (!gtk_text_buffer_get_iter_at_line(buffer, &end, next))
            gtk_text_buffer_get_end_iter(buffer, &end);
        apply_color(buffer, &start, &end, background, 0);
        row = next;
    }
    for (int i = 0; i < span_count; i++) {
        GtkTextIter start, end;
        gtk_text_buffer_get_iter_at_offset(buffer, &start, spans[i].from);
        gtk_text_buffer_get_iter_at_offset(buffer, &end, spans[i].to);
        apply_color(buffer, &start, &end, spans[i].color, spans[i].foreground ? 2 : 1);
    }
    color_change(pane, surface->selected_change, TRUE);
    surface->syncing = 0;
    if (surface->align_blocks && !keep_spacing) {
        surface->needs_alignment = TRUE;
        schedule_alignment(surface);
    }
    gtk_widget_queue_draw(pane->gutter);
    gtk_widget_queue_draw(pane->markers);
}

void hdiff_text_style(void *widget, const char *family, int font_size, int wrap, int line_spacing,
                     int tab_width, int numbers, uint32_t paper, uint32_t ink, uint32_t muted) {
    Surface *surface = g_object_get_data(widget, "hdiff-surface");
    if (!surface) return;
    surface->numbers = numbers;
    surface->muted = muted;
    surface->paper = paper;
    surface->line_spacing = line_spacing;
    char *css = g_strdup_printf("textview, textview text { font-family: \"%s\", monospace; font-size: %dpx; color: #%06x; background-color: #%06x; }",
                                family, font_size, ink, paper);
    for (int i = 0; i < surface->count; i++) {
        Pane *pane = &surface->pane[i];
        gtk_css_provider_load_from_data(pane->css, css, -1);
        gtk_text_view_set_wrap_mode(pane->view, wrap ? GTK_WRAP_WORD_CHAR : GTK_WRAP_NONE);
        gtk_text_view_set_pixels_below_lines(pane->view, line_spacing);
        PangoTabArray *tabs = pango_tab_array_new(1, TRUE);
        PangoLayout *measure = gtk_widget_create_pango_layout(GTK_WIDGET(pane->view), "0");
        int letter;
        pango_layout_get_pixel_size(measure, &letter, NULL);
        pango_tab_array_set_tab(tabs, 0, PANGO_TAB_LEFT, MAX(1, letter) * tab_width);
        gtk_text_view_set_tabs(pane->view, tabs);
        pango_tab_array_free(tabs);
        g_object_unref(measure);
        gtk_widget_set_size_request(pane->gutter, numbers ? MAX(41, font_size * 3) : 0, -1);
        gtk_widget_set_visible(pane->gutter, numbers);
        gtk_widget_queue_draw(pane->gutter);
    }
    g_free(css);
    if (surface->align_blocks) {
        surface->needs_alignment = TRUE;
        schedule_alignment(surface);
    }
}

static gboolean reveal_after_update(gpointer data) {
    Surface *surface = g_object_get_data(data, "hdiff-surface");
    surface->pending_reveal = 0;
    surface->syncing = 1;
    for (int i = 0; i < surface->count; i++) {
        Pane *pane = &surface->pane[i];
        if (!pane->count) continue;
        GtkTextIter iter;
        gtk_text_buffer_get_iter_at_line(gtk_text_view_get_buffer(pane->view), &iter,
                                         find_anchor(pane, surface->reveal_anchor));
        gtk_text_view_scroll_to_iter(pane->view, &iter, 0, TRUE, 0, 0.12);
    }
    surface->syncing = 0;
    return G_SOURCE_REMOVE;
}

void hdiff_text_reveal(void *widget, int anchor) {
    Surface *surface = g_object_get_data(widget, "hdiff-surface");
    if (!surface) return;
    surface->reveal_anchor = anchor;
    // GTK has to finish invalidating text layouts before a scroll can validate the new lines.
    if (!surface->pending_reveal)
        surface->pending_reveal = g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, reveal_after_update,
                                                  g_object_ref(widget), g_object_unref);
}

int hdiff_text_top_anchor(void *widget) {
    Surface *surface = g_object_get_data(widget, "hdiff-surface");
    if (!surface || !surface->pane[0].count) return 0;
    Pane *pane = &surface->pane[0];
    GtkTextIter iter;
    gtk_text_view_get_line_at_y(pane->view, &iter, (int)gtk_adjustment_get_value(pane->vertical), NULL);
    int line = gtk_text_iter_get_line(&iter);
    return pane->lines[MIN(line, pane->count - 1)].anchor;
}

void hdiff_text_on_layout(void *widget, void (*layout)(const int *, int, int, void *),
                          void *data, void (*destroy)(void *)) {
    Surface *surface = g_object_get_data(widget, "hdiff-surface");
    surface->layout = layout;
    surface->layout_data = data;
    surface->destroy_layout = destroy;
    schedule_layout(surface);
}

void hdiff_text_on_anchor(void *widget, int (*select)(int, int, int, void *), void *data, GDestroyNotify destroy) {
    Surface *surface = g_object_get_data(widget, "hdiff-surface");
    if (surface->destroy_selection) surface->destroy_selection(surface->selection_data);
    surface->select = select;
    surface->selection_data = data;
    surface->destroy_selection = destroy;
}
