#include "HDiffGtkSnapshot.h"
#include <dlfcn.h>
#include <gtk/gtk.h>

typedef struct {
    GtkWidget parent;
    HDiffSnapshot snapshot;
    void *data;
    GDestroyNotify destroy;
} HDiffCanvas;
typedef GtkWidgetClass HDiffCanvasClass;

G_DEFINE_TYPE(HDiffCanvas, hdiff_canvas, GTK_TYPE_WIDGET)

static void hdiff_canvas_snapshot(GtkWidget *widget, GtkSnapshot *snapshot) {
    HDiffCanvas *canvas = (HDiffCanvas *)widget;
    canvas->snapshot(snapshot, gtk_widget_get_width(widget), gtk_widget_get_height(widget),
                     hdiff_widget_display_scale(widget), canvas->data);
}

static void hdiff_canvas_finalize(GObject *object) {
    HDiffCanvas *canvas = (HDiffCanvas *)object;
    canvas->destroy(canvas->data);
    G_OBJECT_CLASS(hdiff_canvas_parent_class)->finalize(object);
}

static void hdiff_canvas_class_init(HDiffCanvasClass *klass) {
    GTK_WIDGET_CLASS(klass)->snapshot = hdiff_canvas_snapshot;
    G_OBJECT_CLASS(klass)->finalize = hdiff_canvas_finalize;
}

static void hdiff_canvas_init(HDiffCanvas *canvas) {
    gtk_widget_set_overflow(GTK_WIDGET(canvas), GTK_OVERFLOW_HIDDEN);
}

void *hdiff_snapshot_widget(HDiffSnapshot snapshot, void *data, GDestroyNotify destroy) {
    HDiffCanvas *canvas = g_object_new(hdiff_canvas_get_type(), NULL);
    canvas->snapshot = snapshot;
    canvas->data = data;
    canvas->destroy = destroy;
    return canvas;
}

typedef struct {
    void *(*builder)(void);
    void (*set_bytes)(void *, GBytes *);
    void (*set_format)(void *, GdkMemoryFormat);
    void (*set_width)(void *, int);
    void (*set_height)(void *, int);
    void (*set_stride)(void *, gsize);
    void (*set_color)(void *, void *);
    void *(*linear)(void);
    void (*release_color)(void *);
    GdkTexture *(*build)(void *);
    gboolean available;
} HDiffHDR;

static const HDiffHDR *hdr_functions(void) {
    static HDiffHDR api;
    static gsize initialized;
    if (g_once_init_enter(&initialized)) {
        api = (HDiffHDR){
            .builder = dlsym(RTLD_DEFAULT, "gdk_memory_texture_builder_new"),
            .set_bytes = dlsym(RTLD_DEFAULT, "gdk_memory_texture_builder_set_bytes"),
            .set_format = dlsym(RTLD_DEFAULT, "gdk_memory_texture_builder_set_format"),
            .set_width = dlsym(RTLD_DEFAULT, "gdk_memory_texture_builder_set_width"),
            .set_height = dlsym(RTLD_DEFAULT, "gdk_memory_texture_builder_set_height"),
            .set_stride = dlsym(RTLD_DEFAULT, "gdk_memory_texture_builder_set_stride"),
            .set_color = dlsym(RTLD_DEFAULT, "gdk_memory_texture_builder_set_color_state"),
            .linear = dlsym(RTLD_DEFAULT, "gdk_color_state_get_srgb_linear"),
            .release_color = dlsym(RTLD_DEFAULT, "gdk_color_state_unref"),
            .build = dlsym(RTLD_DEFAULT, "gdk_memory_texture_builder_build"),
        };
        api.available = G_BYTE_ORDER == G_LITTLE_ENDIAN &&
            api.builder && api.set_bytes && api.set_format && api.set_width &&
            api.set_height && api.set_stride && api.set_color && api.linear &&
            api.release_color && api.build;
        g_once_init_leave(&initialized, 1);
    }
    return api.available ? &api : NULL;
}

int hdiff_hdr_texture_available(void) {
    return hdr_functions() != NULL;
}

void *hdiff_hdr_texture(const void *rgba, size_t size, int width, int height) {
    const HDiffHDR *api = hdr_functions();
    if (!api || !rgba || width <= 0 || height <= 0 ||
        width > 16384 || height > 16384 || size != (size_t)width * (size_t)height * 16)
        return NULL;
    void *color = api->linear();
    GBytes *bytes = g_bytes_new(rgba, size);
    void *builder = api->builder();
    api->set_bytes(builder, bytes);
    api->set_format(builder, GDK_MEMORY_R32G32B32A32_FLOAT);
    api->set_width(builder, width);
    api->set_height(builder, height);
    api->set_stride(builder, (gsize)width * 16);
    api->set_color(builder, color);
    GdkTexture *texture = api->build(builder);
    g_object_unref(builder);
    g_bytes_unref(bytes);
    api->release_color(color);
    return texture;
}
