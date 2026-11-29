#include "HDiffGtkSnapshot.h"
#include <gtk/gtk.h>

typedef struct {
    HDiffKeyHandler handle;
    void *data;
    GDestroyNotify destroy;
} KeyHandler;

static int editable_focus(GtkWindow *window) {
    GtkWidget *focus = gtk_window_get_focus(window);
    for (GtkWidget *widget = focus; widget; widget = gtk_widget_get_parent(widget)) {
        if (GTK_IS_EDITABLE(widget)) return gtk_editable_get_editable(GTK_EDITABLE(widget));
        if (GTK_IS_TEXT_VIEW(widget)) return gtk_text_view_get_editable(GTK_TEXT_VIEW(widget));
    }
    return 0;
}

static gboolean key_pressed(GtkEventControllerKey *controller, guint key, guint keycode,
                            GdkModifierType modifiers, gpointer data) {
    (void)keycode;
    KeyHandler *handler = data;
    GtkWindow *window = GTK_WINDOW(gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(controller)));
    modifiers &= GDK_SHIFT_MASK | GDK_CONTROL_MASK | GDK_ALT_MASK | GDK_SUPER_MASK | GDK_META_MASK;
    return handler->handle(gdk_keyval_to_lower(key), modifiers, editable_focus(window), handler->data);
}

static void free_handler(gpointer data, GClosure *closure) {
    (void)closure;
    KeyHandler *handler = data;
    handler->destroy(handler->data);
    g_free(handler);
}

void hdiff_window_on_key(void *window, HDiffKeyHandler handle, void *data, GDestroyNotify destroy) {
    KeyHandler *handler = g_new(KeyHandler, 1);
    *handler = (KeyHandler){handle, data, destroy};
    GtkEventController *controller = gtk_event_controller_key_new();
    gtk_event_controller_set_propagation_phase(controller, GTK_PHASE_CAPTURE);
    g_signal_connect_data(controller, "key-pressed", G_CALLBACK(key_pressed), handler, free_handler, 0);
    gtk_widget_add_controller(GTK_WIDGET(window), controller);
}


void hdiff_window_set_theme(void *window, int dark) {
    GtkWidget *widget = GTK_WIDGET(window);
    GtkSettings *settings = gtk_widget_get_settings(widget);
    gboolean current = FALSE;
    g_object_get(settings, "gtk-application-prefer-dark-theme", &current, NULL);
    if (!!dark != !!current) g_object_set(settings, "gtk-application-prefer-dark-theme", dark != 0, NULL);

    GdkDisplay *display = gtk_widget_get_display(widget);
    if (!g_object_get_data(G_OBJECT(display), "hdiff-menu-theme")) {
        GtkCssProvider *css = gtk_css_provider_new();
        gtk_css_provider_load_from_string(css,
            "window.hdiff-dark menubar { background-color: #242424; color: #ededed; }"
            "window.hdiff-dark menubar > item:hover, window.hdiff-dark menubar > item:focus,"
            "window.hdiff-dark menubar > item.active { background-color: #414146; color: #ffffff; }");
        gtk_style_context_add_provider_for_display(display, GTK_STYLE_PROVIDER(css), GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
        g_object_set_data_full(G_OBJECT(display), "hdiff-menu-theme", css, g_object_unref);
    }
    if (dark) gtk_widget_add_css_class(widget, "hdiff-dark");
    else gtk_widget_remove_css_class(widget, "hdiff-dark");
}
