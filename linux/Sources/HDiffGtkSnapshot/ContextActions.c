#include "HDiffGtkSnapshot.h"
#include <gtk/gtk.h>
#include <math.h>

typedef struct {
    void (*callback)(double, double, void *);
    void *data;
    GDestroyNotify destroy;
} ContextClick;

static void context_release(GtkGestureClick *gesture, int presses, double x, double y, ContextClick *state) {
    if (presses == 1) state->callback(x, y, state->data);
}

static void free_context_click(void *data) {
    ContextClick *state = data;
    state->destroy(state->data);
    g_free(state);
}

static gboolean context_key(GtkEventControllerKey *key, guint keyval, guint keycode,
                            GdkModifierType modifiers, ContextClick *state) {
    if (keyval != GDK_KEY_Menu && !(keyval == GDK_KEY_F10 && (modifiers & GDK_SHIFT_MASK)))
        return FALSE;
    GtkWidget *widget = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(key));
    state->callback(gtk_widget_get_width(widget) / 2, gtk_widget_get_height(widget) / 2, state->data);
    return TRUE;
}

void hdiff_accessible_label(void *widget, const char *name) {
    GtkWidget *target = GTK_WIDGET(widget);
    for (GtkWidget *child = target; child;) {
        if (GTK_IS_BUTTON(child) || GTK_IS_TEXT_VIEW(child) || GTK_IS_DRAWING_AREA(child)) {
            target = child;
            break;
        }
        child = gtk_widget_get_first_child(child);
        if (child && gtk_widget_get_next_sibling(child)) break;
    }
    gtk_accessible_update_property(GTK_ACCESSIBLE(target), GTK_ACCESSIBLE_PROPERTY_LABEL, name, -1);
}

void hdiff_context_click(void *widget, void (*open)(double, double, void *), void *data, void (*destroy)(void *)) {
    ContextClick *state = g_new(ContextClick, 1);
    *state = (ContextClick){open, data, destroy};
    GtkGesture *click = gtk_gesture_click_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(click), GDK_BUTTON_SECONDARY);
    g_object_set_data_full(G_OBJECT(click), "hdiff-context-click", state, free_context_click);
    g_signal_connect(click, "released", G_CALLBACK(context_release), state);
    gtk_widget_add_controller(GTK_WIDGET(widget), GTK_EVENT_CONTROLLER(click));
    GtkEventController *key = gtk_event_controller_key_new();
    // Keep the click controller's state alive until the keyboard controller is disposed.
    g_object_set_data_full(G_OBJECT(key), "hdiff-context-key", g_object_ref(click), g_object_unref);
    g_signal_connect(key, "key-pressed", G_CALLBACK(context_key), state);
    gtk_widget_add_controller(GTK_WIDGET(widget), key);
}

typedef struct {
    void (*activate)(int, void *);
    void *data;
    GDestroyNotify destroy;
    GtkPopover *popover;
} ContextPopup;

static void activate(GtkButton *button, ContextPopup *menu) {
    int index = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(button), "hdiff-context-index"));
    g_object_ref(menu->popover);
    gtk_popover_popdown(menu->popover);
    menu->activate(index, menu->data);
    g_object_unref(menu->popover);
}

static void free_popup(void *data) {
    ContextPopup *menu = data;
    menu->destroy(menu->data);
    g_free(menu);
}

void hdiff_context_menu(void *widget, double x, double y, const char *const *labels, const int *enabled, int count,
                        void (*activate_item)(int, void *), void *data, void (*destroy)(void *)) {
    GtkWidget *popover = gtk_popover_new();
    ContextPopup *state = g_new(ContextPopup, 1);
    *state = (ContextPopup){activate_item, data, destroy, GTK_POPOVER(popover)};
    g_object_set_data_full(G_OBJECT(popover), "hdiff-context-menu", state, free_popup);
    GtkWidget *box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    for (int i = 0; i < count; i++) {
        GtkWidget *button = gtk_button_new_with_label(labels[i]);
        gtk_widget_add_css_class(button, "flat");
        gtk_widget_set_sensitive(button, enabled[i] != 0);
        g_object_set_data(G_OBJECT(button), "hdiff-context-index", GINT_TO_POINTER(i));
        g_signal_connect(button, "clicked", G_CALLBACK(activate), state);
        gtk_box_append(GTK_BOX(box), button);
    }
    GdkRectangle anchor = {(int)x, (int)y, 1, 1};
    gtk_popover_set_child(GTK_POPOVER(popover), box);
    gtk_widget_set_parent(popover, GTK_WIDGET(widget));
    gtk_popover_set_pointing_to(GTK_POPOVER(popover), &anchor);
    gtk_popover_set_has_arrow(GTK_POPOVER(popover), FALSE);
    g_signal_connect(popover, "closed", G_CALLBACK(gtk_widget_unparent), NULL);
    gtk_popover_popup(GTK_POPOVER(popover));
}

typedef struct {
    void (*move)(double, int, void *);
    void *data;
    GDestroyNotify destroy;
} ShelfDrag;

static void shelf_drag_update(GtkGestureDrag *drag, double x, double y, ShelfDrag *state) {
    if (fabs(x) > 12 || fabs(y) > 27) gtk_gesture_set_state(GTK_GESTURE(drag), GTK_EVENT_SEQUENCE_CLAIMED);
}

static void shelf_drag_end(GtkGestureDrag *drag, double x, double y, ShelfDrag *state) {
    GtkWidget *widget = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(drag));
    double start_x, start_y;
    gboolean had_start = gtk_gesture_drag_get_start_point(drag, &start_x, &start_y);
    gboolean out = had_start && fabs(y) > 28 &&
        (start_y + y < -10 || start_y + y > gtk_widget_get_height(widget) + 10);
    if (out || (fabs(x) > 12 && fabs(x) > fabs(y))) state->move(x, out, state->data);
}

static void free_shelf_drag(void *data) {
    ShelfDrag *state = data;
    state->destroy(state->data);
    g_free(state);
}

void hdiff_shelf_drag(void *widget, void (*move)(double, int, void *), void *data, void (*destroy)(void *)) {
    GtkGesture *drag = gtk_gesture_drag_new();
    gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(drag), GTK_PHASE_CAPTURE);
    ShelfDrag *state = g_new(ShelfDrag, 1);
    *state = (ShelfDrag){move, data, destroy};
    g_object_set_data_full(G_OBJECT(drag), "hdiff-shelf-drag", state, free_shelf_drag);
    g_signal_connect(drag, "drag-update", G_CALLBACK(shelf_drag_update), state);
    g_signal_connect(drag, "drag-end", G_CALLBACK(shelf_drag_end), state);
    gtk_widget_add_controller(GTK_WIDGET(widget), GTK_EVENT_CONTROLLER(drag));
}

typedef struct {
    int (*click)(void *);
    void *data;
    GDestroyNotify destroy;
    gboolean double_click;
} ModifierClick;

static void modifier_pressed(GtkGestureClick *gesture, int presses, double x, double y, ModifierClick *state) {
    gboolean matches = state->double_click ? presses == 2 : presses == 1 &&
        (gtk_event_controller_get_current_event_state(GTK_EVENT_CONTROLLER(gesture)) & GDK_ALT_MASK);
    if (matches && state->click(state->data))
        gtk_gesture_set_state(GTK_GESTURE(gesture), GTK_EVENT_SEQUENCE_CLAIMED);
}

static void free_modifier_click(void *data) {
    ModifierClick *state = data;
    state->destroy(state->data);
    g_free(state);
}

void hdiff_modifier_click(void *widget, int double_click, int (*click)(void *), void *data, void (*destroy)(void *)) {
    GtkGesture *gesture = gtk_gesture_click_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(gesture), GDK_BUTTON_PRIMARY);
    gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(gesture), GTK_PHASE_CAPTURE);
    ModifierClick *state = g_new(ModifierClick, 1);
    *state = (ModifierClick){click, data, destroy, double_click != 0};
    g_object_set_data_full(G_OBJECT(gesture), "hdiff-modifier-click", state, free_modifier_click);
    g_signal_connect(gesture, "pressed", G_CALLBACK(modifier_pressed), state);
    gtk_widget_add_controller(GTK_WIDGET(widget), GTK_EVENT_CONTROLLER(gesture));
}
