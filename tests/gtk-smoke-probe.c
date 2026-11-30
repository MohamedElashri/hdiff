#include <glib/gstdio.h>
#include <gtk/gtk.h>

static void describe_second_paragraph(GtkTextView *view, GString *rows) {
    GtkTextIter start;
    if (!gtk_text_buffer_get_iter_at_line(gtk_text_view_get_buffer(view), &start, 1))
        return;
    int top;
    gtk_text_view_get_line_yrange(view, &start, &top, NULL);
    gboolean highlighted = FALSE;
    GSList *tags = gtk_text_iter_get_tags(&start);
    for (GSList *tag = tags; tag && !highlighted; tag = tag->next)
        g_object_get(tag->data, "background-set", &highlighted, NULL);
    g_slist_free(tags);
    g_string_append_printf(rows, "GtkTextView\tSecond paragraph\t%d\t%d\n", highlighted, top);
}

static void describe_paragraph_colors(GtkTextView *view, GString *rows) {
    GtkTextIter start;
    GtkTextBuffer *buffer = gtk_text_view_get_buffer(view);
    gtk_text_buffer_get_start_iter(buffer, &start);
    for (int line = 0; line < 16 && !gtk_text_iter_is_end(&start); line++) {
        GtkTextIter end = start;
        if (!gtk_text_iter_ends_line(&end)) gtk_text_iter_forward_to_line_end(&end);
        g_autoptr(GSList) tags = gtk_text_iter_get_tags(&start);
        unsigned rgb = 0;
        for (GSList *tag = tags; tag; tag = tag->next) {
            g_autoptr(GdkRGBA) background = NULL;
            g_object_get(tag->data, "paragraph-background-rgba", &background, NULL);
            if (background)
                rgb = ((unsigned)(background->red * 255 + .5) << 16) |
                      ((unsigned)(background->green * 255 + .5) << 8) |
                       (unsigned)(background->blue * 255 + .5);
        }
        g_autofree char *line_text = gtk_text_iter_get_text(&start, &end);
        g_autofree char *name = g_strescape(line_text, NULL);
        g_string_append_printf(rows, "GtkTextView\tParagraph: %s\t%d\t%u\n", name, line, rgb);
        if (!gtk_text_iter_forward_line(&start)) break;
    }
}

/* Test-only widget inspection. The smoke runner gives each app a private directory. */
static void describe(GtkWidget *widget, GtkWidget *window, GString *rows) {
    if (!gtk_widget_get_mapped(widget))
        return;
    if (GTK_IS_TEXT_VIEW(widget) && g_getenv("HDIFF_SMOKE_TEXT_LAYOUT"))
        describe_second_paragraph(GTK_TEXT_VIEW(widget), rows);
    if (GTK_IS_TEXT_VIEW(widget) && g_getenv("HDIFF_SMOKE_CHANGE_COLORS"))
        describe_paragraph_colors(GTK_TEXT_VIEW(widget), rows);

    const char *label = NULL;
    if (GTK_IS_LABEL(widget))
        label = gtk_label_get_text(GTK_LABEL(widget));
    else if (GTK_IS_ENTRY(widget))
        label = gtk_entry_get_placeholder_text(GTK_ENTRY(widget));
    if (!label)
        label = gtk_widget_get_tooltip_text(widget);

    graphene_rect_t bounds;
    if (label && gtk_widget_is_sensitive(widget) && gtk_widget_compute_bounds(widget, window, &bounds)
        && bounds.size.width > 0 && bounds.size.height > 0) {
        g_autofree char *escaped = g_strescape(label, NULL);
        g_string_append_printf(rows, "%s\t%s\t%.0f\t%.0f\n", G_OBJECT_TYPE_NAME(widget), escaped,
                               bounds.origin.x + bounds.size.width / 2, bounds.origin.y + bounds.size.height / 2);
    }

    for (GtkWidget *child = gtk_widget_get_first_child(widget); child; child = gtk_widget_get_next_sibling(child))
        describe(child, window, rows);
}

static gboolean activate_menu_item(GActionGroup *actions, GMenuModel *menu, const char *label) {
    for (gint index = 0; menu && index < g_menu_model_get_n_items(menu); index++) {
        g_autofree char *item_label = NULL;
        g_autofree char *action = NULL;
        if (g_menu_model_get_item_attribute(menu, index, G_MENU_ATTRIBUTE_LABEL, "s", &item_label)
            && g_strcmp0(item_label, label) == 0
            && g_menu_model_get_item_attribute(menu, index, G_MENU_ATTRIBUTE_ACTION, "s", &action)
            && g_str_has_prefix(action, "app.")
            && g_action_group_has_action(actions, action + 4)) {
            g_action_group_activate_action(actions, action + 4, NULL);
            return TRUE;
        }
        g_autoptr(GMenuModel) submenu = g_menu_model_get_item_link(menu, index, G_MENU_LINK_SUBMENU);
        g_autoptr(GMenuModel) section = g_menu_model_get_item_link(menu, index, G_MENU_LINK_SECTION);
        if (activate_menu_item(actions, submenu, label) || activate_menu_item(actions, section, label))
            return TRUE;
    }
    return FALSE;
}

static gboolean capture(gpointer unused) {
    (void)unused;
    const char *trigger = g_getenv("HDIFF_SMOKE_TRIGGER");
    const char *output = g_getenv("HDIFF_SMOKE_WIDGETS");
    g_autofree char *menu_item = NULL;
    if (!gtk_is_initialized() || !trigger || !output
        || !g_file_get_contents(trigger, &menu_item, NULL, NULL) || g_unlink(trigger) != 0)
        return G_SOURCE_CONTINUE;

    GApplication *app = g_application_get_default();
    if (*menu_item && GTK_IS_APPLICATION(app)
        && !activate_menu_item(G_ACTION_GROUP(app), gtk_application_get_menubar(GTK_APPLICATION(app)), menu_item))
        g_printerr("No native menu action for %s\n", menu_item);

    g_autoptr(GString) rows = g_string_new(NULL);
    GListModel *windows = gtk_window_get_toplevels();
    for (guint i = 0; i < g_list_model_get_n_items(windows); i++) {
        g_autoptr(GtkWindow) window = g_list_model_get_item(windows, i);
        if (gtk_window_is_active(window))
            describe(GTK_WIDGET(window), GTK_WIDGET(window), rows);
    }
    g_file_set_contents(output, rows->str, rows->len, NULL);
    return G_SOURCE_CONTINUE;
}

__attribute__((constructor)) static void install_probe(void) {
    g_timeout_add(75, capture, NULL);
}
