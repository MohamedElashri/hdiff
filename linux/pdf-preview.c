#include <cairo.h>
#include <dlfcn.h>
#include <gio/gio.h>
#include <stdio.h>
#include <unistd.h>
#include <math.h>

typedef struct {
    GObject *(*open)(const char *, const char *, GError **);
    int (*count)(GObject *);
    GObject *(*page)(GObject *, int);
    void (*size)(GObject *, double *, double *);
    void (*render)(GObject *, cairo_t *);
} PDFLibrary;

static gboolean load_pdf_library(PDFLibrary *api) {
    void *library = dlopen("libpoppler-glib.so.8", RTLD_NOW | RTLD_LOCAL);
    if (!library) return FALSE;
    api->open = dlsym(library, "poppler_document_new_from_file");
    api->count = dlsym(library, "poppler_document_get_n_pages");
    api->page = dlsym(library, "poppler_document_get_page");
    api->size = dlsym(library, "poppler_page_get_size");
    api->render = dlsym(library, "poppler_page_render");
    if (api->open && api->count && api->page && api->size && api->render) return TRUE;
    dlclose(library);
    return FALSE;
}

static cairo_status_t append_png(void *closure, const unsigned char *bytes, unsigned int length) {
    g_byte_array_append(closure, bytes, length);
    return CAIRO_STATUS_SUCCESS;
}

static GBytes *pdf_preview(const char *path, int number, int *pages, char **error) {
    PDFLibrary api;
    *pages = 0;
    *error = NULL;
    if (!load_pdf_library(&api)) {
        *error = g_strdup("Install the Poppler GLib runtime to preview PDFs here.");
        return NULL;
    }
    GError *failure = NULL;
    g_autofree char *uri = g_filename_to_uri(path, NULL, &failure);
    g_autoptr(GObject) document = uri ? api.open(uri, NULL, &failure) : NULL;
    if (!document) {
        *error = failure ? g_utf8_make_valid(failure->message, -1) : g_strdup("This PDF could not be opened.");
        g_clear_error(&failure);
        return NULL;
    }
    *pages = api.count(document);
    g_autoptr(GObject) page = number > 0 && number <= *pages ? api.page(document, number - 1) : NULL;
    if (!page) return NULL;

    double width, height;
    api.size(page, &width, &height);
    if (!isfinite(width) || !isfinite(height) || width <= 0 || height <= 0) return NULL;
    double scale = 900 / MAX(width, height);
    cairo_surface_t *surface = cairo_image_surface_create(CAIRO_FORMAT_RGB24,
        MAX(1, (int)ceil(width * scale)), MAX(1, (int)ceil(height * scale)));
    cairo_t *context = cairo_create(surface);
    cairo_set_source_rgb(context, 1, 1, 1);
    cairo_paint(context);
    cairo_scale(context, scale, scale);
    api.render(page, context);
    cairo_status_t status = cairo_status(context);
    cairo_destroy(context);
    g_autoptr(GByteArray) png = g_byte_array_new();
    if (status == CAIRO_STATUS_SUCCESS) status = cairo_surface_write_to_png_stream(surface, append_png, png);
    cairo_surface_destroy(surface);
    return status == CAIRO_STATUS_SUCCESS ? g_byte_array_free_to_bytes(g_steal_pointer(&png)) : NULL;
}

int main(int argc, char **argv) {
    if (argc != 3) return 2;
    gint64 page = g_ascii_strtoll(argv[2], NULL, 10);
    if (page <= 0 || page > G_MAXINT) return 2;
    // Bound the work even if a malformed document stalls its parser.
    alarm(8);
    int pages;
    g_autofree char *error = NULL;
    g_autoptr(GBytes) png = pdf_preview(argv[1], (int)page, &pages, &error);
    if (!png) {
        g_print("%s", error ? error : "This PDF page could not be rendered.");
        return 1;
    }
    gsize length;
    const void *bytes = g_bytes_get_data(png, &length);
    if (printf("%d\n", pages) < 0 || fwrite(bytes, 1, length, stdout) != length) return 1;
    return fflush(stdout) == 0 ? 0 : 1;
}
