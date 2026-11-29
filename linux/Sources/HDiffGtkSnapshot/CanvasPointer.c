#include "HDiffGtkSnapshot.h"
#include <gtk/gtk.h>
#include <math.h>

typedef struct {
    gboolean vertical;
    double last;
    void (*resize)(double, void *);
    void *data;
    GDestroyNotify destroy;
} ResizeGrip;

static void resize_begin(GtkGestureDrag *gesture, double x, double y, ResizeGrip *grip) {
    grip->last = 0;
}

static void resize_update(GtkGestureDrag *gesture, double x, double y, ResizeGrip *grip) {
    double total = grip->vertical ? y : x;
    double delta = total - grip->last;
    grip->last = total;
    grip->resize(delta, grip->data);
}

static void free_resize_grip(void *data) {
    ResizeGrip *grip = data;
    grip->destroy(grip->data);
    g_free(grip);
}

void hdiff_resize_grip(void *widget, int vertical, void (*resize)(double, void *), void *data, void (*destroy)(void *)) {
    ResizeGrip *grip = g_new0(ResizeGrip, 1);
    grip->vertical = vertical;
    grip->resize = resize;
    grip->data = data;
    grip->destroy = destroy;
    GtkGesture *drag = gtk_gesture_drag_new();
    g_object_set_data_full(G_OBJECT(drag), "hdiff-resize-grip", grip, free_resize_grip);
    g_signal_connect(drag, "drag-begin", G_CALLBACK(resize_begin), grip);
    g_signal_connect(drag, "drag-update", G_CALLBACK(resize_update), grip);
    gtk_widget_set_cursor_from_name(GTK_WIDGET(widget), vertical ? "row-resize" : "col-resize");
    gtk_widget_add_controller(GTK_WIDGET(widget), GTK_EVENT_CONTROLLER(drag));
}

typedef struct {
    HDiffCanvasPointer handle;
    void *data;
    GDestroyNotify destroy;
    double drag_x;
    double drag_y;
    double pinch_scale;
    gboolean dragging;
} CanvasPointer;

double hdiff_widget_display_scale(void *widget) {
    GtkNative *native = gtk_widget_get_native(GTK_WIDGET(widget));
    GdkSurface *surface = native ? gtk_native_get_surface(native) : NULL;
    return surface ? gdk_surface_get_scale(surface) : 1.0;
}

static void send(GtkEventController *controller, CanvasPointer *state, int event, double x, double y) {
    GtkWidget *widget = gtk_event_controller_get_widget(controller);
    state->handle(event, x, y, gtk_widget_get_width(widget), gtk_widget_get_height(widget),
                  hdiff_widget_display_scale(widget), state->data);
}

static void motion(GtkEventControllerMotion *controller, double x, double y, CanvasPointer *state) {
    if (!state->dragging) send(GTK_EVENT_CONTROLLER(controller), state, HDIFF_CANVAS_MOVE, x, y);
}

static void leave(GtkEventControllerMotion *controller, CanvasPointer *state) {
    send(GTK_EVENT_CONTROLLER(controller), state, HDIFF_CANVAS_LEAVE, 0, 0);
}

static void drag_begin(GtkGestureDrag *drag, double x, double y, CanvasPointer *state) {
    state->dragging = FALSE;
    state->drag_x = x;
    state->drag_y = y;
    send(GTK_EVENT_CONTROLLER(drag), state, HDIFF_CANVAS_DRAG_BEGIN, x, y);
}

static void drag_update(GtkGestureDrag *drag, double x, double y, CanvasPointer *state) {
    if (!state->dragging && fabs(x) < 4 && fabs(y) < 4) return;
    state->dragging = TRUE;
    send(GTK_EVENT_CONTROLLER(drag), state, HDIFF_CANVAS_DRAG, x, y);
}

static void drag_end(GtkGestureDrag *drag, double x, double y, CanvasPointer *state) {
    if (!state->dragging && fabs(x) < 4 && fabs(y) < 4) {
        send(GTK_EVENT_CONTROLLER(drag), state, HDIFF_CANVAS_CLICK, state->drag_x + x, state->drag_y + y);
    }
    state->dragging = FALSE;
}

static void drag_cancel(GtkGesture *gesture, GdkEventSequence *sequence, CanvasPointer *state) {
    (void)gesture;
    (void)sequence;
    state->dragging = FALSE;
}

static gboolean scroll(GtkEventControllerScroll *controller, double x, double y, CanvasPointer *state) {
    GtkEventController *event = GTK_EVENT_CONTROLLER(controller);
    if (gtk_event_controller_get_current_event_state(event) & GDK_CONTROL_MASK) {
        double step = gtk_event_controller_scroll_get_unit(controller) == GDK_SCROLL_UNIT_WHEEL ? 0.18 : 0.012;
        send(event, state, HDIFF_CANVAS_ZOOM, exp(-y * step), 0);
    } else {
        double step = gtk_event_controller_scroll_get_unit(controller) == GDK_SCROLL_UNIT_WHEEL ? 36 : 1;
        send(event, state, HDIFF_CANVAS_PAN, -x * step, -y * step);
    }
    return TRUE;
}

static void pinch_begin(GtkGesture *gesture, GdkEventSequence *sequence, CanvasPointer *state) {
    (void)gesture;
    (void)sequence;
    state->pinch_scale = 1;
}

static void pinch_changed(GtkGestureZoom *gesture, double scale, CanvasPointer *state) {
    if (scale <= 0) return;
    send(GTK_EVENT_CONTROLLER(gesture), state, HDIFF_CANVAS_ZOOM, scale / state->pinch_scale, 0);
    state->pinch_scale = scale;
}

static void free_pointer(gpointer data) {
    CanvasPointer *state = data;
    state->destroy(state->data);
    g_free(state);
}

void hdiff_canvas_on_pointer(void *widget, HDiffCanvasPointer handle, void *data, GDestroyNotify destroy) {
    CanvasPointer *state = g_new0(CanvasPointer, 1);
    state->handle = handle;
    state->data = data;
    state->destroy = destroy;
    state->pinch_scale = 1;
    g_object_set_data_full(G_OBJECT(widget), "hdiff-canvas-pointer", state, free_pointer);

    GtkEventController *pointer = gtk_event_controller_motion_new();
    g_signal_connect(pointer, "motion", G_CALLBACK(motion), state);
    g_signal_connect(pointer, "leave", G_CALLBACK(leave), state);
    gtk_widget_add_controller(GTK_WIDGET(widget), pointer);

    GtkGesture *drag = gtk_gesture_drag_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(drag), GDK_BUTTON_PRIMARY);
    g_signal_connect(drag, "drag-begin", G_CALLBACK(drag_begin), state);
    g_signal_connect(drag, "drag-update", G_CALLBACK(drag_update), state);
    g_signal_connect(drag, "drag-end", G_CALLBACK(drag_end), state);
    g_signal_connect(drag, "cancel", G_CALLBACK(drag_cancel), state);
    gtk_widget_add_controller(GTK_WIDGET(widget), GTK_EVENT_CONTROLLER(drag));

    GtkEventController *wheel = gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES);
    g_signal_connect(wheel, "scroll", G_CALLBACK(scroll), state);
    gtk_widget_add_controller(GTK_WIDGET(widget), wheel);

    GtkGesture *zoom = gtk_gesture_zoom_new();
    g_signal_connect(zoom, "begin", G_CALLBACK(pinch_begin), state);
    g_signal_connect(zoom, "scale-changed", G_CALLBACK(pinch_changed), state);
    gtk_widget_add_controller(GTK_WIDGET(widget), GTK_EVENT_CONTROLLER(zoom));
}
