#include "HDiffGtkSnapshot.h"
#include <gtk/gtk.h>
#include <math.h>

typedef struct { double top, height; } RowPosition;

typedef struct {
    const char *names[2];
    const HDiffReportRow *rows;
    const HDiffReportSpan *spans;
    size_t count;
    gboolean numbers, wrap;
    int font_size;
    RowPosition *positions;
    PangoLayout *layout;
    double width, height;
    int pages;
} Report;

static double cell(Report *report, const char *text, int number, int offset, int count) {
    char *prefix = report->numbers && number > 0 ? g_strdup_printf("%5d  ", number) : NULL;
    char *line = prefix ? g_strconcat(prefix, text, NULL) : NULL;
    size_t prefix_size = prefix ? strlen(prefix) : 0;
    pango_layout_set_text(report->layout, line ? line : text, -1);
    g_free(prefix);
    g_free(line);
    PangoAttrList *attributes = NULL;
    if (count > 0) {
        attributes = pango_attr_list_new();
        for (int index = 0; index < count; index++) {
            HDiffReportSpan span = report->spans[offset + index];
            PangoAttribute *highlight = pango_attr_background_new(0xffff, 0xe4e4, 0x8d8d);
            highlight->start_index = prefix_size + span.start;
            highlight->end_index = prefix_size + span.end;
            pango_attr_list_insert(attributes, highlight);
        }
    }
    pango_layout_set_attributes(report->layout, attributes);
    if (attributes) pango_attr_list_unref(attributes);
    int height;
    pango_layout_get_size(report->layout, NULL, &height);
    return height / (double)PANGO_SCALE;
}

static void begin_print(GtkPrintOperation *operation, GtkPrintContext *context, Report *report) {
    report->width = gtk_print_context_get_width(context);
    report->height = gtk_print_context_get_height(context) - 40;
    report->layout = gtk_print_context_create_pango_layout(context);
    PangoFontDescription *font = pango_font_description_from_string("monospace");
    pango_font_description_set_size(font, report->font_size * PANGO_SCALE);
    pango_layout_set_font_description(report->layout, font);
    pango_font_description_free(font);
    pango_layout_set_wrap(report->layout, PANGO_WRAP_WORD_CHAR);
    pango_layout_set_width(report->layout, report->wrap ? (report->width / 2 - 12) * PANGO_SCALE : -1);
    report->positions = g_new(RowPosition, report->count);
    double top = 0;
    for (size_t index = 0; index < report->count; ++index) {
        const HDiffReportRow *row = &report->rows[index];
        double left = cell(report, row->left, row->left_number, 0, 0);
        double right = cell(report, row->right, row->right_number, 0, 0);
        double height = MAX(left, right) + 4;
        double remaining = report->height - fmod(top, report->height);
        if (height <= report->height && height > remaining) top += remaining;
        report->positions[index] = (RowPosition){top, height};
        top += height;
    }
    report->pages = MAX(1, ceil(top / report->height));
    gtk_print_operation_set_n_pages(operation, report->pages);
}

static void label(GtkPrintContext *context, const char *text, double x, double y, double width) {
    cairo_t *cr = gtk_print_context_get_cairo_context(context);
    PangoLayout *layout = gtk_print_context_create_pango_layout(context);
    PangoFontDescription *font = pango_font_description_from_string("sans 9");
    pango_layout_set_font_description(layout, font);
    pango_font_description_free(font);
    pango_layout_set_text(layout, text, -1);
    pango_layout_set_single_paragraph_mode(layout, TRUE);
    pango_layout_set_width(layout, width * PANGO_SCALE);
    pango_layout_set_ellipsize(layout, PANGO_ELLIPSIZE_END);
    cairo_move_to(cr, x, y);
    pango_cairo_show_layout(cr, layout);
    g_object_unref(layout);
}

static void draw_page(GtkPrintOperation *operation, GtkPrintContext *context, int page, Report *report) {
    (void)operation;
    cairo_t *cr = gtk_print_context_get_cairo_context(context);
    double half = report->width / 2;
    cairo_set_source_rgb(cr, .12, .12, .12);
    label(context, report->names[0], 6, 0, half - 12);
    label(context, report->names[1], half + 6, 0, half - 12);
    char *footer = g_strdup_printf("Page %d of %d", page + 1, report->pages);
    label(context, footer, 6, report->height + 24, report->width - 12);
    g_free(footer);
    cairo_save(cr);
    cairo_rectangle(cr, 0, 18, report->width, report->height);
    cairo_clip(cr);
    double offset = page * report->height;
    size_t lo = 0, hi = report->count;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        if (report->positions[mid].top + report->positions[mid].height <= offset) lo = mid + 1;
        else hi = mid;
    }
    static const double fills[4][3] = {{1,1,1}, {.89,.94,1}, {.99,.88,.87}, {.87,.95,.89}};
    for (size_t index = lo; index < report->count; ++index) {
        double y = report->positions[index].top - offset + 18;
        if (y >= 18 + report->height) break;
        const HDiffReportRow *row = &report->rows[index];
        const double *fill = fills[CLAMP(row->kind,0,3)];
        cairo_set_source_rgb(cr, fill[0], fill[1], fill[2]);
        cairo_rectangle(cr, 0, y, report->width, report->positions[index].height);
        cairo_fill(cr);
        cairo_set_source_rgb(cr, .10, .10, .10);
        for (int side = 0; side < 2; ++side) {
            cairo_save(cr);
            cairo_rectangle(cr, side * half, y, half, report->positions[index].height);
            cairo_clip(cr);
            if (side) cell(report, row->right, row->right_number, row->right_offset, row->right_count);
            else cell(report, row->left, row->left_number, row->left_offset, row->left_count);
            cairo_move_to(cr, side * half + 6, y + 2);
            pango_cairo_show_layout(cr, report->layout);
            cairo_restore(cr);
        }
    }
    cairo_set_source_rgb(cr, .78, .78, .78);
    cairo_set_line_width(cr, .5);
    cairo_move_to(cr, half, 18);
    cairo_line_to(cr, half, 18 + report->height);
    cairo_stroke(cr);
    cairo_restore(cr);
}

char *hdiff_text_report(const char *path, void *parent, const char *left, const char *right,
                        const HDiffReportRow *rows, size_t count, const HDiffReportSpan *spans, int numbers, int wrap,
                        const char *paper, int landscape, int font_size) {
    Report report = {.names = {left, right}, .rows = rows, .spans = spans, .count = count, .numbers = numbers, .wrap = wrap,
                     .font_size = CLAMP(font_size, 7, 14)};
    GtkPrintOperation *operation = gtk_print_operation_new();
    gtk_print_operation_set_unit(operation, GTK_UNIT_POINTS);
    gtk_print_operation_set_job_name(operation, "hdiff comparison");
    if (path) {
        GtkPageSetup *setup = gtk_page_setup_new();
        GtkPaperSize *size = gtk_paper_size_new(paper);
        gtk_page_setup_set_paper_size_and_default_margins(setup, size);
        gtk_paper_size_free(size);
        gtk_page_setup_set_orientation(setup, landscape ? GTK_PAGE_ORIENTATION_LANDSCAPE : GTK_PAGE_ORIENTATION_PORTRAIT);
        gtk_print_operation_set_default_page_setup(operation, setup);
        g_object_unref(setup);
        gtk_print_operation_set_export_filename(operation, path);
    }
    g_signal_connect(operation, "begin-print", G_CALLBACK(begin_print), &report);
    g_signal_connect(operation, "draw-page", G_CALLBACK(draw_page), &report);
    GError *error = NULL;
    gtk_print_operation_run(operation, path ? GTK_PRINT_OPERATION_ACTION_EXPORT : GTK_PRINT_OPERATION_ACTION_PRINT_DIALOG,
                            parent ? GTK_WINDOW(parent) : NULL, &error);
    g_clear_object(&report.layout);
    g_free(report.positions);
    g_object_unref(operation);
    if (!error) return NULL;
    char *message = g_strdup(error->message);
    g_error_free(error);
    return message;
}
